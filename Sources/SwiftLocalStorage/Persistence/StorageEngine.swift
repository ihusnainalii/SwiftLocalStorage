import Foundation

/// What a record is: a DTO addressed by type + ID, or a value addressed by a free-form key.
enum RecordKind: String, Sendable {
    case entity
    case keyValue = "kv"
}

/// A record to insert or replace. The engine owns `createdAt` / `updatedAt`.
struct RecordWrite: Sendable, Equatable {
    var key: String
    var kind: RecordKind
    var typeName: String
    var payload: Data
    var expiresAt: Date?
    /// The DTO version of `payload` (see ``LocalStorageVersioned``).
    var schemaVersion = 1
    /// Index slot values when the type is ``LocalStorageIndexed``; `nil` clears them.
    var index: IndexValues?
    /// Record the write in the sync journal, in the same transaction (synced types only).
    var journal = false
    /// The modification time to store instead of the batch's `now` (remote changes keep theirs).
    var updatedAt: Date?
}

/// One pending local change in the sync journal.
struct JournalSnapshot: Sendable, Equatable {
    var key: String
    var typeName: String
    var isDeletion: Bool
    var revision: Int
}

/// What the remote side last agreed on for a record.
struct SyncMetadataSnapshot: Sendable, Equatable {
    var key: String
    var remoteTag: Data?
    var basePayload: Data?
    var baseVersion: Int?
    var remoteModifiedAt: Date?
}

/// A resolved batch of remote changes, applied in one transaction.
struct RemoteApplyBatch: Sendable {
    struct Deletion: Sendable, Equatable {
        var key: String
        var typeName: String
        /// Leave a tombstone (the resolver chose to delete on both sides).
        var journal: Bool
    }

    var writes: [RecordWrite] = []
    var deletions: [Deletion] = []
    var metadata: [SyncMetadataSnapshot] = []
    var removedMetadata: [String] = []
    var clearedJournal: [String] = []
    /// The journal revision each touched key was resolved against (0 = no entry). A key whose
    /// journal changed since is left untouched and reported back, so a local edit that raced the
    /// apply is never overwritten.
    var expectedRevisions: [String: Int] = [:]
}

/// An immutable copy of a stored record, never a live `@Model` object, so it can leave the actor.
struct RecordSnapshot: Sendable, Equatable {
    var key: String
    var kind: RecordKind
    var typeName: String
    var payload: Data
    var schemaVersion: Int
    var createdAt: Date
    var updatedAt: Date
    var expiresAt: Date?

    func isExpired(at now: Date) -> Bool {
        expiresAt.map { $0 <= now } ?? false
    }
}

/// The record-level persistence port behind ``LocalStorage``. It deals in keys and bytes only;
/// encoding, key building and expiry policy live in ``LocalStorage``.
///
/// Default: ``SwiftDataEngine``. Tests: `InMemoryStorageEngine`.
///
/// Every method that takes `now` treats rows with `expiresAt <= now` as absent.
protocol StorageEngine: Sendable {
    /// Inserts or replaces every write atomically: either all land or none do.
    /// - Returns: the keys that did not exist before (the rest were updates).
    @discardableResult
    func upsert(_ writes: [RecordWrite], now: Date) async throws -> Set<String>

    /// Replaces only the payload and its version (a migration write-back) and, when `index` is
    /// given, the index slots: timestamps, expiry and sequence are untouched. A missing key is a no-op.
    func rewrite(key: String, payload: Data, schemaVersion: Int, index: IndexValues?) async throws

    /// Keys of entity records of `typeName` whose index signature isn't `signature` (including
    /// records never indexed), expired or not.
    func staleIndexKeys(typeName: String, signature: String) async throws -> [String]

    /// Replaces only the index slots of `key`. A missing key is a no-op.
    func setIndex(key: String, values: IndexValues) async throws

    /// The record for `key`, expired or not.
    func record(forKey key: String) async throws -> RecordSnapshot?

    /// Live records of one kind + type matching `index` (if any), in `index.order` when given or
    /// else `sort` order (ties broken by insertion order), skipping `offset` and returning at most
    /// `limit`. Expired rows of the type are purged as a side effect.
    func records(
        kind: RecordKind, typeName: String, now: Date,
        sort: StorageSort, limit: Int?, offset: Int, index: IndexQuery?
    ) async throws -> [RecordSnapshot]

    /// Number of live records of one kind + type matching `index` (if any).
    func count(kind: RecordKind, typeName: String, now: Date, index: IndexQuery?) async throws -> Int

    /// Deletes the given keys; missing keys are ignored.
    func delete(keys: [String]) async throws

    /// Deletes every record of one kind + type, expired or not.
    func deleteAll(kind: RecordKind, typeName: String) async throws

    /// Deletes every record with `expiresAt <= now`; returns how many.
    func deleteExpired(now: Date) async throws -> Int

    /// Deletes everything, including the sync journal, metadata and adapter state.
    func deleteAll() async throws

    // MARK: Sync (journaling engines only; others get the defaults below)

    /// Deletes `keys`, leaving tombstones in the journal when `journal` is set.
    func delete(keys: [String], journal: Bool) async throws

    /// Deletes every record of one kind + type, leaving tombstones when `journal` is set.
    func deleteAll(kind: RecordKind, typeName: String, journal: Bool) async throws

    /// Up to `limit` pending journal entries, oldest revision first.
    func journal(limit: Int) async throws -> [JournalSnapshot]

    /// The pending journal entries for `keys`.
    func journalEntries(forKeys keys: [String]) async throws -> [String: JournalSnapshot]

    /// The sync metadata for `keys`.
    func syncMetadata(forKeys keys: [String]) async throws -> [String: SyncMetadataSnapshot]

    /// Journals every live, non-expiring entity of `typeName` that was never synced and has no
    /// pending entry (records saved before the type opted in to sync); returns how many.
    func journalUnsynced(typeName: String) async throws -> Int

    /// Clears each entry whose revision still matches and records the pushed state as synced.
    func acknowledge(_ acks: [SyncAcknowledgement]) async throws

    /// Applies `batch` in one transaction; returns the keys skipped because their journal changed.
    func applyRemote(_ batch: RemoteApplyBatch, now: Date) async throws -> Set<String>

    /// Clears the journal, sync metadata and adapter state; records are kept.
    func resetSync() async throws

    /// An adapter's opaque state.
    func syncState(named name: String) async throws -> Data?

    /// Stores (or with `nil`, removes) an adapter's opaque state.
    func setSyncState(_ data: Data?, named name: String) async throws
}

/// Thrown by engines that don't keep a sync journal.
struct SyncNotSupported: Error {}

extension StorageEngine {
    func delete(keys: [String], journal: Bool) async throws { try await delete(keys: keys) }
    func deleteAll(kind: RecordKind, typeName: String, journal: Bool) async throws {
        try await deleteAll(kind: kind, typeName: typeName)
    }
    func journal(limit: Int) async throws -> [JournalSnapshot] { throw SyncNotSupported() }
    func journalEntries(forKeys keys: [String]) async throws -> [String: JournalSnapshot] {
        throw SyncNotSupported()
    }
    func syncMetadata(forKeys keys: [String]) async throws -> [String: SyncMetadataSnapshot] {
        throw SyncNotSupported()
    }
    func journalUnsynced(typeName: String) async throws -> Int { throw SyncNotSupported() }
    func acknowledge(_ acks: [SyncAcknowledgement]) async throws { throw SyncNotSupported() }
    func applyRemote(_ batch: RemoteApplyBatch, now: Date) async throws -> Set<String> { throw SyncNotSupported() }
    func resetSync() async throws { throw SyncNotSupported() }
    func syncState(named name: String) async throws -> Data? { throw SyncNotSupported() }
    func setSyncState(_ data: Data?, named name: String) async throws { throw SyncNotSupported() }
}
