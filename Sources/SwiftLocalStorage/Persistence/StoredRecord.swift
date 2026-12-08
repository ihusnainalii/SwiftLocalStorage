import Foundation
import SwiftData

/// Version 1 of the package's own SwiftData schema: a single envelope table. Frozen, kept only
/// so existing stores can migrate.
///
/// Consumer DTOs never become `@Model`s; they are encoded into ``StoredRecord/payload``.
/// Any change to this table ships as a new `VersionedSchema` plus a stage in
/// ``StorageMigrationPlan``, never as an edit to this type.
enum StorageSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    static var models: [any PersistentModel.Type] { [StoredRecord.self] }

    @Model
    final class StoredRecord {
        /// `e|<typeName>|<id>` for entities, `kv|<key>` for key-value entries.
        @Attribute(.unique) var key: String
        /// ``RecordKind`` raw value.
        var kind: String
        var typeName: String
        var payload: Data
        var schemaVersion: Int
        var createdAt: Date
        var updatedAt: Date
        /// `nil` means the record never expires.
        var expiresAt: Date?

        init(
            key: String, kind: String, typeName: String, payload: Data,
            schemaVersion: Int, createdAt: Date, updatedAt: Date, expiresAt: Date?
        ) {
            self.key = key
            self.kind = kind
            self.typeName = typeName
            self.payload = payload
            self.schemaVersion = schemaVersion
            self.createdAt = createdAt
            self.updatedAt = updatedAt
            self.expiresAt = expiresAt
        }
    }
}

/// Version 2 (frozen, kept so existing stores can migrate) adds `sequence`: a per-store insertion counter that breaks
/// `createdAt` ties, so records saved in one batch keep their insertion order.
enum StorageSchemaV2: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(2, 0, 0) }
    static var models: [any PersistentModel.Type] { [StoredRecord.self] }

    @Model
    final class StoredRecord {
        /// `e|<typeName>|<id>` for entities, `kv|<key>` for key-value entries.
        @Attribute(.unique) var key: String
        /// ``RecordKind`` raw value.
        var kind: String
        var typeName: String
        var payload: Data
        var schemaVersion: Int
        var createdAt: Date
        var updatedAt: Date
        /// `nil` means the record never expires.
        var expiresAt: Date?
        /// Insertion order within the store; assigned once, kept on update. Rows migrated from V1
        /// get `0` and fall back to `createdAt` order.
        var sequence: Int = 0

        init(
            key: String, kind: String, typeName: String, payload: Data,
            schemaVersion: Int, createdAt: Date, updatedAt: Date, expiresAt: Date?, sequence: Int
        ) {
            self.key = key
            self.kind = kind
            self.typeName = typeName
            self.payload = payload
            self.schemaVersion = schemaVersion
            self.createdAt = createdAt
            self.updatedAt = updatedAt
            self.expiresAt = expiresAt
            self.sequence = sequence
        }
    }
}

/// Version 3 adds three string and three number index slots plus the signature of the index
/// declaration they were computed with (see ``LocalStorageIndexed``). All nullable.
enum StorageSchemaV3: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(3, 0, 0) }
    static var models: [any PersistentModel.Type] { [StoredRecord.self] }

    @Model
    final class StoredRecord {
        /// `e|<typeName>|<id>` for entities, `kv|<key>` for key-value entries.
        @Attribute(.unique) var key: String
        /// ``RecordKind`` raw value.
        var kind: String
        var typeName: String
        var payload: Data
        /// The DTO version of `payload` (see ``LocalStorageVersioned``).
        var schemaVersion: Int
        var createdAt: Date
        var updatedAt: Date
        /// `nil` means the record never expires.
        var expiresAt: Date?
        /// Insertion order within the store; assigned once, kept on update.
        var sequence: Int = 0
        // Index slots: slot N of a type's declaration uses sN (string) or nN (number).
        var s0: String?
        var s1: String?
        var s2: String?
        var n0: Double?
        var n1: Double?
        var n2: Double?
        /// `name:kind|…` of the declaration the slots were filled with; `nil` = not indexed.
        var indexSignature: String?

        init(
            key: String, kind: String, typeName: String, payload: Data,
            schemaVersion: Int, createdAt: Date, updatedAt: Date, expiresAt: Date?, sequence: Int
        ) {
            self.key = key
            self.kind = kind
            self.typeName = typeName
            self.payload = payload
            self.schemaVersion = schemaVersion
            self.createdAt = createdAt
            self.updatedAt = updatedAt
            self.expiresAt = expiresAt
            self.sequence = sequence
        }

        /// Stores `values` in the slots, or clears them for a non-indexed record.
        func apply(_ values: IndexValues?) {
            s0 = values?.strings[0]
            s1 = values?.strings[1]
            s2 = values?.strings[2]
            n0 = values?.numbers[0]
            n1 = values?.numbers[1]
            n2 = values?.numbers[2]
            indexSignature = values?.signature
        }
    }
}

/// Version 4 adds the sync tables (journal, per-record sync metadata, adapter state) next to an
/// unchanged V3 `StoredRecord`. The sync tables stay empty unless a type opts in to sync.
enum StorageSchemaV4: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(4, 0, 0) }
    static var models: [any PersistentModel.Type] {
        [StoredRecord.self, SyncJournalEntry.self, SyncRecordMetadata.self, SyncStateEntry.self]
    }

    typealias StoredRecord = StorageSchemaV3.StoredRecord

    /// One pending local change per key: the latest upsert, or a tombstone.
    @Model
    final class SyncJournalEntry {
        @Attribute(.unique) var key: String
        var typeName: String
        var isDeletion: Bool
        /// Store-wide, monotonic; an acknowledgement only clears the revision it pushed.
        var revision: Int

        init(key: String, typeName: String, isDeletion: Bool, revision: Int) {
            self.key = key
            self.typeName = typeName
            self.isDeletion = isDeletion
            self.revision = revision
        }
    }

    /// What the remote side last agreed on for a record.
    @Model
    final class SyncRecordMetadata {
        @Attribute(.unique) var key: String
        /// Opaque to the core: an adapter's change tag (CloudKit system fields, an ETag, …).
        var remoteTag: Data?
        /// The last synced payload, the base for three-way merges.
        var basePayload: Data?
        var baseVersion: Int?
        var remoteModifiedAt: Date?

        init(key: String) {
            self.key = key
        }
    }

    /// Opaque adapter state (sync cursors) and the journal's revision counter.
    @Model
    final class SyncStateEntry {
        @Attribute(.unique) var name: String
        var data: Data

        init(name: String, data: Data) {
            self.name = name
            self.data = data
        }
    }
}

/// The schema new containers are opened with. Bump this (and add a migration stage) together
/// with every new `VersionedSchema`; `StoredRecord` and the container both follow it.
typealias CurrentStorageSchema = StorageSchemaV4

/// The current schema's model types.
typealias StoredRecord = CurrentStorageSchema.StoredRecord
typealias SyncJournalEntry = CurrentStorageSchema.SyncJournalEntry
typealias SyncRecordMetadata = CurrentStorageSchema.SyncRecordMetadata
typealias SyncStateEntry = CurrentStorageSchema.SyncStateEntry

/// The migration plan every container is opened with.
enum StorageMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [StorageSchemaV1.self, StorageSchemaV2.self, StorageSchemaV3.self, StorageSchemaV4.self]
    }
    static var stages: [MigrationStage] { [v1ToV2, v2ToV3, v3ToV4] }

    /// Adds the empty sync tables; records are untouched.
    static var v3ToV4: MigrationStage {
        MigrationStage.lightweight(fromVersion: StorageSchemaV3.self, toVersion: StorageSchemaV4.self)
    }

    /// Adds the nullable index columns; existing records are re-indexed lazily on first query.
    static var v2ToV3: MigrationStage {
        MigrationStage.lightweight(fromVersion: StorageSchemaV2.self, toVersion: StorageSchemaV3.self)
    }

    /// Adds `sequence` with its default value; no data transformation needed.
    static var v1ToV2: MigrationStage {
        MigrationStage.lightweight(fromVersion: StorageSchemaV1.self, toVersion: StorageSchemaV2.self)
    }
}
