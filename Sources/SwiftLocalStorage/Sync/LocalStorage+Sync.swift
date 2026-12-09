import Foundation

extension LocalStorage {
    /// The sync adapter API for this store. **Preview** API.
    @_spi(SwiftLocalStorageSync) public var sync: LocalStorageSync { LocalStorageSync(storage: self) }
}

/// What a sync adapter uses to move changes between this store and a remote side. **Preview** API.
///
/// The core keeps the journal, tombstones and conflict resolution; the adapter only moves bytes:
///
/// 1. ``pendingChanges(limit:)``, then send them, then ``acknowledge(_:)`` what the remote accepted.
/// 2. ``apply(_:)`` what arrived from the remote side, then save the adapter's cursor with
///    ``setState(_:named:)``. Save the cursor only after `apply` returns.
@_spi(SwiftLocalStorageSync)
public struct LocalStorageSync: Sendable {
    let storage: LocalStorage

    /// Up to `limit` pending local changes, oldest first.
    public func pendingChanges(limit: Int = 200) async throws -> [PendingSyncChange] {
        let engine = storage.engine
        let entries = try await storage.perform("sync pending", level: .debug) {
            try await engine.journal(limit: limit)
        }
        let tags = try await storage.perform("sync metadata", level: .debug) {
            try await engine.syncMetadata(forKeys: entries.map(\.key))
        }
        var changes: [PendingSyncChange] = []
        for entry in entries {
            let operation: PendingSyncChange.Operation
            if entry.isDeletion {
                operation = .delete
            } else {
                // ponytail: one read per pending upsert; batch it if adapters pull large pages.
                let read = { try await engine.record(forKey: entry.key) }
                guard let record = try await storage.perform("sync read \(entry.key)", level: .debug, read) else {
                    continue
                }
                operation = .upsert(
                    payload: record.payload, schemaVersion: record.schemaVersion, modifiedAt: record.updatedAt)
            }
            changes.append(
                PendingSyncChange(
                    key: entry.key, typeName: entry.typeName,
                    id: String(entry.key.dropFirst(StorageKey.entity(typeName: entry.typeName, id: "").count)),
                    operation: operation, revision: entry.revision, remoteTag: tags[entry.key]?.remoteTag))
        }
        return changes
    }

    /// Records that the remote side accepted these changes. An entry edited again since it was
    /// read by ``pendingChanges(limit:)`` stays pending.
    public func acknowledge(_ acknowledgements: [SyncAcknowledgement]) async throws {
        guard !acknowledgements.isEmpty else { return }
        let engine = storage.engine
        try await storage.perform("sync acknowledge ×\(acknowledgements.count)", level: .info) {
            try await engine.acknowledge(acknowledgements)
        }
    }

    /// Applies changes from the remote side in one transaction, resolving conflicts with pending
    /// local changes through each type's ``LocalStorageSyncable/resolve(_:)``. Observers of the
    /// affected types are notified as for local writes.
    @discardableResult
    public func apply(_ changes: [RemoteSyncChange]) async throws -> SyncApplyReport {
        var report = SyncApplyReport()
        // The last change per key wins, as the remote side would have it.
        let latest = Dictionary(changes.map { ($0.key, $0) }, uniquingKeysWith: { _, newer in newer })
        var seen = Set<String>()
        let keys = changes.map(\.key).filter { seen.insert($0).inserted }
        var pending = keys.compactMap { latest[$0] }
        // A local write can land between reading the journal and applying; those keys are resolved again.
        for _ in 0..<5 where !pending.isEmpty {
            pending = try await applyOnce(pending, report: &report)
        }
        guard pending.isEmpty else {
            throw LocalStorageError.persistenceFailed(underlying: SyncApplyContention(keys: pending.map(\.key)))
        }
        return report
    }

    /// Records saved before `type` was registered for sync, queued so they upload. Returns how many.
    @discardableResult
    public func enqueueExisting<T: LocalStorageSyncable>(_ type: T.Type) async throws -> Int {
        let typeName = StorageKey.typeName(of: type)
        precondition(storage.isSynced(typeName), "\(typeName) is not in LocalStorageConfiguration.syncedTypes")
        let engine = storage.engine
        let queued = try await storage.perform("sync enqueue \(typeName)", level: .info) {
            try await engine.journalUnsynced(typeName: typeName)
        }
        if queued > 0 { storage.journalSignal.fire() }
        return queued
    }

    /// Fires after every write that changes the journal (a synced save or delete, a merged
    /// conflict, a queued backlog), so an adapter knows there is work to send. Ends when the
    /// consuming task is cancelled.
    public func journalChanges() -> AsyncStream<Void> {
        let signal = storage.journalSignal
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let token = signal.subscribe { continuation.yield() }
            continuation.onTermination = { _ in signal.unsubscribe(token) }
        }
    }

    /// Clears the journal, sync metadata and adapter state while keeping every record, for a
    /// fresh start (for example after the user switches iCloud accounts). Follow it with
    /// ``enqueueExisting(_:)`` for each synced type to upload the local records again.
    public func resetSyncState() async throws {
        let engine = storage.engine
        try await storage.perform("sync reset", level: .info) { try await engine.resetSync() }
    }

    /// Queues every never-synced record of every registered type (see ``enqueueExisting(_:)``).
    /// Returns how many.
    @discardableResult
    public func enqueueAllExisting() async throws -> Int {
        let engine = storage.engine
        var queued = 0
        for typeName in storage.syncedTypes.keys.sorted() {
            queued += try await storage.perform("sync enqueue \(typeName)", level: .info) {
                try await engine.journalUnsynced(typeName: typeName)
            }
        }
        if queued > 0 { storage.journalSignal.fire() }
        return queued
    }

    /// An adapter's saved state, such as a sync cursor.
    public func state(named name: String) async throws -> Data? {
        let engine = storage.engine
        return try await storage.perform("sync state \(name)", level: .debug) {
            try await engine.syncState(named: name)
        }
    }

    /// Saves (or with `nil`, removes) an adapter's state. ``LocalStorage/removeAll()`` clears it.
    public func setState(_ data: Data?, named name: String) async throws {
        let engine = storage.engine
        try await storage.perform("sync set state \(name)", level: .debug) {
            try await engine.setSyncState(data, named: name)
        }
    }

    // MARK: - Apply

    /// One pass: resolve every change against the current journal and apply the batch. Returns
    /// the changes whose keys were edited locally meanwhile.
    private func applyOnce(
        _ changes: [RemoteSyncChange], report: inout SyncApplyReport
    ) async throws
        -> [RemoteSyncChange]
    {
        let engine = storage.engine
        let keys = changes.map(\.key)
        let (journal, metadata) = try await storage.perform("sync apply lookup ×\(keys.count)", level: .debug) {
            (try await engine.journalEntries(forKeys: keys), try await engine.syncMetadata(forKeys: keys))
        }
        var plan = ApplyPlan()
        for change in changes {
            // Match registered prefixes rather than splitting: names and IDs may contain "|".
            guard
                let (typeName, type) = storage.syncedTypes.first(where: {
                    change.key.hasPrefix(StorageKey.entity(typeName: $0.key, id: ""))
                })
            else {
                plan.report.skipped += 1
                continue
            }
            let read = { try await engine.record(forKey: change.key) }
            let local = try await storage.perform("sync read \(change.key)", level: .debug, read)
            plan.batch.expectedRevisions[change.key] = journal[change.key]?.revision ?? 0
            try resolve(
                type, change, typeName: typeName, entry: journal[change.key], local: local,
                metadata: metadata[change.key], into: &plan)
        }
        let batch = plan.batch
        let now = storage.now()
        let skipped = try await storage.perform("sync apply ×\(changes.count)", level: .info) {
            try await engine.applyRemote(batch, now: now)
        }
        if batch.writes.contains(where: \.journal) || batch.deletions.contains(where: \.journal) {
            storage.journalSignal.fire()
        }
        for write in batch.writes where !skipped.contains(write.key) {
            storage.indexedSignatures.wrote(write.typeName, write.index?.signature)
        }
        for (typeName, events) in plan.events {
            storage.hub.publish(events.filter { !skipped.contains($0.key) }.map(\.change), to: typeName)
        }
        report.applied += plan.report.applied - plan.appliedKeys.intersection(skipped).count
        report.conflicts += plan.report.conflicts - plan.conflictKeys.intersection(skipped).count
        report.skipped += plan.report.skipped
        report.undecodable += plan.report.undecodable
        return changes.filter { skipped.contains($0.key) }
    }

    /// Plans `change` for a registered type: fast-forward, or resolve a conflict with a pending entry.
    private func resolve<T: LocalStorageSyncable>(
        _ type: T.Type, _ change: RemoteSyncChange, typeName: String, entry: JournalSnapshot?,
        local: RecordSnapshot?, metadata: SyncMetadataSnapshot?, into plan: inout ApplyPlan
    ) throws {
        let key = change.key
        // The version this device already synced (typically the echo of its own push): nothing new.
        if let tag = change.remoteTag, metadata?.remoteTag == tag { return }
        var remote: T?
        var remoteMetadata = SyncMetadataSnapshot(key: key, remoteTag: change.remoteTag)
        var remoteModifiedAt = Date.distantPast
        var remoteDecodable = true
        if case .upsert(let payload, let version, let modifiedAt) = change.operation {
            remote = try? decode(type, payload: payload, version: version, key: key)
            remoteDecodable = remote != nil
            remoteMetadata.basePayload = payload
            remoteMetadata.baseVersion = version
            remoteMetadata.remoteModifiedAt = modifiedAt
            remoteModifiedAt = modifiedAt
        } else if case .delete(let deletedAt) = change.operation {
            remoteModifiedAt = deletedAt
        }
        let localValue = local.flatMap { try? decode(type, payload: $0.payload, version: $0.schemaVersion, key: key) }

        guard let entry else {
            takeRemote(
                change, remote: remote, local: (local, localValue), typeName: typeName,
                metadata: remoteMetadata, clearEntry: false, into: &plan)
            if !remoteDecodable { plan.report.undecodable += 1 }
            return
        }

        plan.report.conflicts += 1
        plan.conflictKeys.insert(key)
        // An undecodable side can't be merged: the remote version wins.
        guard remoteDecodable, entry.isDeletion || localValue != nil else {
            if !remoteDecodable { plan.report.undecodable += 1 }
            takeRemote(
                change, remote: remote, local: (local, localValue), typeName: typeName,
                metadata: remoteMetadata, clearEntry: true, into: &plan)
            return
        }
        let base = metadata.flatMap { meta in
            meta.basePayload.flatMap { try? decode(type, payload: $0, version: meta.baseVersion ?? 1, key: key) }
        }
        let conflict = SyncConflict(
            local: entry.isDeletion ? nil : localValue, remote: remote, base: base,
            localModifiedAt: local?.updatedAt ?? .distantPast, remoteModifiedAt: remoteModifiedAt)

        switch T.resolve(conflict) {
        case .keepRemote:
            takeRemote(
                change, remote: remote, local: (local, localValue), typeName: typeName,
                metadata: remoteMetadata, clearEntry: true, into: &plan)
        case .keepLocal:
            // Stays pending, now based on the remote version so the next push replaces it.
            plan.batch.metadata.append(remoteMetadata)
        case .merged(let value):
            plan.batch.writes.append(
                RecordWrite(
                    key: key, kind: .entity, typeName: typeName, payload: try storage.encode(value), expiresAt: nil,
                    schemaVersion: StorageKey.version(of: T.self), index: indexValues(for: value), journal: true))
            plan.batch.metadata.append(remoteMetadata)
            plan.record(key, typeName, local == nil ? .inserted(value) : .updated(value))
        case .delete:
            if case .delete = change.operation {
                takeRemote(
                    change, remote: remote, local: (local, localValue), typeName: typeName,
                    metadata: remoteMetadata, clearEntry: true, into: &plan)
            } else {
                // Leave a tombstone based on the remote version, so the next push deletes it there.
                plan.batch.metadata.append(remoteMetadata)
                if local != nil {
                    plan.batch.deletions.append(.init(key: key, typeName: typeName, journal: true))
                    if let localValue { plan.record(key, typeName, .deleted(localValue)) }
                }
            }
        }
    }

    /// Writes or deletes the remote version locally, without journaling.
    private func takeRemote<T: LocalStorageSyncable>(
        _ change: RemoteSyncChange, remote: T?, local localState: (record: RecordSnapshot?, value: T?),
        typeName: String,
        metadata: SyncMetadataSnapshot, clearEntry: Bool, into plan: inout ApplyPlan
    ) {
        let (key, local, localValue) = (change.key, localState.record, localState.value)
        if clearEntry { plan.batch.clearedJournal.append(key) }
        plan.report.applied += 1
        plan.appliedKeys.insert(key)
        switch change.operation {
        case .upsert(let payload, let version, let modifiedAt):
            plan.batch.writes.append(
                RecordWrite(
                    key: key, kind: .entity, typeName: typeName, payload: payload, expiresAt: nil,
                    schemaVersion: version, index: remote.flatMap { indexValues(for: $0) }, updatedAt: modifiedAt))
            plan.batch.metadata.append(metadata)
            if let remote { plan.record(key, typeName, local == nil ? .inserted(remote) : .updated(remote)) }
        case .delete:
            plan.batch.removedMetadata.append(key)
            if local != nil {
                plan.batch.deletions.append(.init(key: key, typeName: typeName, journal: false))
                if let localValue { plan.record(key, typeName, .deleted(localValue)) }
            }
        }
    }

    /// Decodes a payload at `version` as `T`, running migration steps in memory (no write-back).
    private func decode<T: LocalStorageSyncable>(_ type: T.Type, payload: Data, version: Int, key: String) throws -> T {
        let current = StorageKey.version(of: type)
        guard version != current else { return try storage.decodePayload(type, payload, key: key) }
        let record = RecordSnapshot(
            key: key, kind: .entity, typeName: StorageKey.typeName(of: type), payload: payload,
            schemaVersion: version, createdAt: .distantPast, updatedAt: .distantPast, expiresAt: nil)
        return try storage.decodePayload(type, try storage.migrate(record, to: current), key: key)
    }
}

/// The writes, events and counts planned for one apply pass.
private struct ApplyPlan {
    var batch = RemoteApplyBatch()
    var events: [String: [(key: String, change: RawChange)]] = [:]
    var report = SyncApplyReport()
    var appliedKeys = Set<String>()
    var conflictKeys = Set<String>()

    mutating func record(_ key: String, _ typeName: String, _ change: RawChange) {
        events[typeName, default: []].append((key, change))
    }
}

/// Local writes kept racing an apply; the adapter can simply retry later.
struct SyncApplyContention: Error {
    let keys: [String]
}

/// Notifies journal observers; handlers run outside the lock.
final class JournalSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [UUID: @Sendable () -> Void] = [:]

    func subscribe(_ handler: @escaping @Sendable () -> Void) -> UUID {
        let token = UUID()
        lock.withLock { handlers[token] = handler }
        return token
    }

    func unsubscribe(_ token: UUID) {
        _ = lock.withLock { handlers.removeValue(forKey: token) }
    }

    func fire() {
        lock.withLock { Array(handlers.values) }.forEach { $0() }
    }
}
