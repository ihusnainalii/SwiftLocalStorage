import CloudKit
import Foundation
@_spi(SwiftLocalStorageSync) import SwiftLocalStorage

/// The adapter's logic: turns `CKSyncEngine` callbacks into `storage.sync` calls and back.
/// It talks to the engine only through ``SyncEngineDriver``, so it is fully testable.
actor CloudKitSyncCoordinator {
    /// Adapter state names in the store.
    static let engineStateName = "cloudkit"
    static let hashedKeysStateName = "cloudkit.hashed-keys"
    /// Most records sent in one batch.
    static let batchSize = 200

    let storage: LocalStorage
    let mapper: CloudKitRecordMapper
    private let emit: @Sendable (CloudKitSyncEvent) -> Void
    private var driver: (any SyncEngineDriver)?
    /// The journal revision of each record in the batch being sent, to acknowledge exactly it.
    private var inFlight: [String: Int] = [:]
    /// Hashed record name → key, for records whose key is too long to be its name.
    private var hashedKeys: [String: String]?

    init(
        storage: LocalStorage, mapper: CloudKitRecordMapper = CloudKitRecordMapper(),
        emit: @escaping @Sendable (CloudKitSyncEvent) -> Void
    ) {
        self.storage = storage
        self.mapper = mapper
        self.emit = emit
    }

    func attach(_ driver: any SyncEngineDriver) {
        self.driver = driver
    }

    func detach() {
        driver = nil
        inFlight.removeAll()
    }

    // MARK: - State

    func savedEngineState() async throws -> Data? {
        try await storage.sync.state(named: Self.engineStateName)
    }

    /// Saves CKSyncEngine's state. It arrives after the changes it describes were applied.
    func handleStateUpdate(_ data: Data) async {
        await report { try await storage.sync.setState(data, named: Self.engineStateName) }
    }

    // MARK: - Outgoing

    /// Ensures the zone exists and tells the engine about every pending journal entry.
    func seedPending() async {
        await driver?.addPendingZoneSave(mapper.zone)
        await journalChanged()
    }

    /// Tells the engine which records have local changes waiting.
    func journalChanged() async {
        guard let driver else { return }
        await report {
            let pending = try await storage.sync.pendingChanges(limit: .max)
            var saves: [CKRecord.ID] = []
            var deletes: [CKRecord.ID] = []
            for change in pending {
                let id = try await recordID(forKey: change.key)
                if case .delete = change.operation { deletes.append(id) } else { saves.append(id) }
            }
            await driver.addPendingSaves(saves)
            await driver.addPendingDeletes(deletes)
        }
    }

    /// The next records to save and delete, read from the journal.
    func nextBatch() async -> (saves: [CKRecord], deletes: [CKRecord.ID]) {
        var saves: [CKRecord] = []
        var deletes: [CKRecord.ID] = []
        await report {
            for change in try await storage.sync.pendingChanges(limit: Self.batchSize) {
                let id = try await recordID(forKey: change.key)
                if let record = try mapper.record(for: change) {
                    saves.append(record)
                } else {
                    deletes.append(id)
                }
                inFlight[change.key] = change.revision
            }
        }
        return (saves, deletes)
    }

    /// Acknowledges what CloudKit accepted and recovers from what it rejected.
    func handleSent(
        saved: [CKRecord], deleted: [CKRecord.ID],
        failedSaves: [(record: CKRecord, error: CKError)], failedDeletes: [CKRecord.ID: CKError]
    ) async {
        var acknowledgements: [SyncAcknowledgement] = []
        for record in saved {
            guard let key = record[CloudKitRecordMapper.Field.key] as? String,
                let revision = inFlight.removeValue(forKey: key)
            else { continue }
            acknowledgements.append(
                SyncAcknowledgement(
                    key: key, revision: revision, remoteTag: CloudKitRecordMapper.systemFields(of: record)))
        }
        for id in deleted {
            guard let key = key(for: id), let revision = inFlight.removeValue(forKey: key) else { continue }
            acknowledgements.append(SyncAcknowledgement(key: key, revision: revision, remoteTag: nil))
        }
        for (id, error) in failedDeletes {
            guard let key = key(for: id), let revision = inFlight.removeValue(forKey: key) else { continue }
            if error.code == .unknownItem {
                // Already gone on the server: the deletion is done.
                acknowledgements.append(SyncAcknowledgement(key: key, revision: revision, remoteTag: nil))
            } else {
                emit(.failed(error))
            }
        }
        await report { try await storage.sync.acknowledge(acknowledgements) }
        for (record, error) in failedSaves {
            await recover(record, from: error)
        }
    }

    private func recover(_ record: CKRecord, from error: CKError) async {
        let key = record[CloudKitRecordMapper.Field.key] as? String
        if let key { inFlight[key] = nil }
        switch error.code {
        case .serverRecordChanged:
            // Someone else saved first: merge their version through the type's resolver.
            if let server = error.serverRecord {
                await report { try await storage.sync.apply([try mapper.remoteChange(from: server)]) }
            }
            await journalChanged()  // re-adds the record if the journal still holds a change
        case .zoneNotFound, .userDeletedZone:
            await driver?.addPendingZoneSave(mapper.zone)
            await journalChanged()  // re-adds the record if the journal still holds a change
        case .unknownItem:
            // Deleted on the server: resolve it as a remote deletion, which drops the stale tag
            // and (by default) keeps the local edit so it is created again.
            if let key {
                await report {
                    try await storage.sync.apply([
                        RemoteSyncChange(key: key, operation: .delete(deletedAt: Date()), remoteTag: nil)
                    ])
                }
            }
            await journalChanged()  // re-adds the record if the journal still holds a change
        default:
            emit(.failed(error))
        }
    }

    // MARK: - Incoming

    /// Applies records and deletions fetched from CloudKit.
    func handleFetched(modified: [CKRecord], deleted: [CKRecord.ID]) async {
        await report {
            var changes: [RemoteSyncChange] = []
            for record in modified {
                guard record.recordType == CloudKitRecordMapper.recordType else { continue }
                let change = try mapper.remoteChange(from: record)
                try await remember(record.recordID.recordName, key: change.key)
                changes.append(change)
            }
            for id in deleted {
                guard let key = key(for: id) else { continue }
                changes.append(RemoteSyncChange(key: key, operation: .delete(deletedAt: Date()), remoteTag: nil))
            }
            try await storage.sync.apply(changes)
        }
    }

    // MARK: - Account

    /// Sign-out or switch: clear sync state (records stay) and queue local data for the next
    /// account. Sign-in: queue local data that never synced.
    func handleAccountChange(_ change: CloudKitAccountChange) async {
        inFlight.removeAll()
        await report {
            if change != .signedIn {
                try await storage.sync.resetSyncState()
                hashedKeys = [:]
            }
            try await storage.sync.enqueueAllExisting()
        }
        emit(.accountChanged(change))
        if change != .signedOut { await seedPending() }
    }

    /// The zone was deleted or purged (for example from iCloud settings): start over against a
    /// fresh zone, uploading every local record again.
    func handleZoneDeleted() async {
        inFlight.removeAll()
        await report {
            try await storage.sync.resetSyncState()
            hashedKeys = [:]
            try await storage.sync.enqueueAllExisting()
        }
        await seedPending()
    }

    // MARK: - Keys

    private func recordID(forKey key: String) async throws -> CKRecord.ID {
        let id = mapper.recordID(forKey: key)
        try await remember(id.recordName, key: key)
        return id
    }

    private func key(for id: CKRecord.ID) -> String? {
        CloudKitRecordMapper.isHashed(id.recordName) ? hashedKeys?[id.recordName] : id.recordName
    }

    /// Persists hashed name → key, so a deletion (which carries only the name) maps back.
    private func remember(_ recordName: String, key: String) async throws {
        guard CloudKitRecordMapper.isHashed(recordName) else { return }
        if hashedKeys == nil {
            let stored = try await storage.sync.state(named: Self.hashedKeysStateName)
            hashedKeys = try stored.map { try JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        }
        guard hashedKeys?[recordName] != key else { return }
        hashedKeys?[recordName] = key
        try await storage.sync.setState(try JSONEncoder().encode(hashedKeys), named: Self.hashedKeysStateName)
    }

    /// Runs `body`, reporting a failure as an event instead of throwing into CloudKit.
    private func report(_ body: () async throws -> Void) async {
        do { try await body() } catch { emit(.failed(error)) }
    }
}
