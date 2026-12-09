import CloudKit
import Foundation
@_spi(SwiftLocalStorageSync) import SwiftLocalStorage

/// Syncs a ``LocalStorage`` with the user's private iCloud database through `CKSyncEngine`.
/// **Preview** API.
///
/// ```swift
/// let cloud = CloudKitSyncAdapter(storage: storage, containerIdentifier: "iCloud.com.example.notes")
/// await cloud.start()
/// for await event in cloud.events { … }
/// ```
///
/// The app needs the iCloud capability (CloudKit, with this container) and, for push-driven
/// sync, Background Modes with remote notifications. Only types in
/// `LocalStorageConfiguration.syncedTypes` sync; local data is never deleted by the adapter.
@_spi(SwiftLocalStorageSync)
public final class CloudKitSyncAdapter: Sendable {
    /// What the adapter is doing. One stream per adapter; iterate it from one place.
    public let events: AsyncStream<CloudKitSyncEvent>

    private let continuation: AsyncStream<CloudKitSyncEvent>.Continuation
    private let coordinator: CloudKitSyncCoordinator
    private let containerIdentifier: String
    private let session = Session()

    public init(storage: LocalStorage, containerIdentifier: String) {
        let (events, continuation) = AsyncStream.makeStream(of: CloudKitSyncEvent.self)
        self.events = events
        self.continuation = continuation
        self.containerIdentifier = containerIdentifier
        coordinator = CloudKitSyncCoordinator(storage: storage, emit: { continuation.yield($0) })
    }

    deinit {
        continuation.finish()
    }

    /// Starts syncing automatically: resumes from saved state, creates the zone if needed, queues
    /// pending local changes and follows new ones. Calling it again while running does nothing.
    public func start() async {
        await session.start(coordinator: coordinator, containerIdentifier: containerIdentifier) {
            self.continuation.yield($0)
        }
    }

    /// Stops syncing. Local data and pending changes are kept for the next ``start()``.
    public func stop() async {
        await session.stop(coordinator: coordinator)
    }

    /// Fetches remote changes, then sends local ones, now (for pull-to-refresh or a "Sync now"
    /// button). Does nothing until ``start()`` has been called.
    public func syncNow() async throws {
        guard let engine = await session.engine else { return }
        try await engine.fetchChanges()
        try await engine.sendChanges()
    }
}

/// The running engine, its delegate and the journal observer.
private actor Session {
    private(set) var engine: CKSyncEngine?
    private var delegate: EngineDelegate?
    private var journalTask: Task<Void, Never>?

    func start(
        coordinator: CloudKitSyncCoordinator, containerIdentifier: String,
        emit: @escaping @Sendable (CloudKitSyncEvent) -> Void
    ) async {
        guard engine == nil else { return }
        let delegate = EngineDelegate(coordinator: coordinator, emit: emit)
        var serialization: CKSyncEngine.State.Serialization?
        do {
            serialization = try await coordinator.savedEngineState().map {
                try JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0)
            }
        } catch {
            emit(.failed(error))  // unreadable state: start fresh; CloudKit refetches what it needs
        }
        let database = CKContainer(identifier: containerIdentifier).privateCloudDatabase
        let engine = CKSyncEngine(
            CKSyncEngine.Configuration(database: database, stateSerialization: serialization, delegate: delegate))
        self.engine = engine
        self.delegate = delegate
        await coordinator.attach(CKSyncEngineDriver(engine: engine))
        await coordinator.seedPending()
        let changes = coordinator.storage.sync.journalChanges()
        journalTask = Task {
            for await _ in changes { await coordinator.journalChanged() }
        }
    }

    func stop(coordinator: CloudKitSyncCoordinator) async {
        journalTask?.cancel()
        journalTask = nil
        await coordinator.detach()
        engine = nil
        delegate = nil
    }
}

/// Forwards `CKSyncEngine` callbacks to the coordinator.
private final class EngineDelegate: CKSyncEngineDelegate, Sendable {
    let coordinator: CloudKitSyncCoordinator
    let emit: @Sendable (CloudKitSyncEvent) -> Void

    init(coordinator: CloudKitSyncCoordinator, emit: @escaping @Sendable (CloudKitSyncEvent) -> Void) {
        self.coordinator = coordinator
        self.emit = emit
    }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        switch event {
        case .stateUpdate(let update):
            if let data = try? JSONEncoder().encode(update.stateSerialization) {
                await coordinator.handleStateUpdate(data)
            }
        case .accountChange(let change):
            await coordinator.handleAccountChange(Self.accountChange(change.changeType))
        case .fetchedDatabaseChanges(let changes):
            if changes.deletions.contains(where: { $0.zoneID == coordinator.mapper.zoneID }) {
                await coordinator.handleZoneDeleted()
            }
        case .fetchedRecordZoneChanges(let changes):
            await coordinator.handleFetched(
                modified: changes.modifications.map(\.record), deleted: changes.deletions.map(\.recordID))
        case .sentRecordZoneChanges(let sent):
            await coordinator.handleSent(
                saved: sent.savedRecords, deleted: sent.deletedRecordIDs,
                failedSaves: sent.failedRecordSaves.map { ($0.record, $0.error) },
                failedDeletes: sent.failedRecordDeletes)
        case .sentDatabaseChanges(let sent):
            sent.failedZoneSaves.forEach { emit(.failed($0.error)) }
        case .willFetchChanges, .willSendChanges:
            emit(.syncing)
        case .didFetchChanges, .didSendChanges:
            emit(.upToDate)
        case .willFetchRecordZoneChanges, .didFetchRecordZoneChanges:
            break
        @unknown default:
            break
        }
    }

    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let batch = await coordinator.nextBatch()
        guard !batch.saves.isEmpty || !batch.deletes.isEmpty else { return nil }
        return CKSyncEngine.RecordZoneChangeBatch(recordsToSave: batch.saves, recordIDsToDelete: batch.deletes)
    }

    static func accountChange(_ type: CKSyncEngine.Event.AccountChange.ChangeType) -> CloudKitAccountChange {
        switch type {
        case .signIn: .signedIn
        case .signOut: .signedOut
        case .switchAccounts: .switched
        @unknown default: .switched
        }
    }
}
