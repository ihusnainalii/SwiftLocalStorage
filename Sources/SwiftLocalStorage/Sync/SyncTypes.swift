import Foundation

/// A local change waiting to be pushed by a sync adapter. **Preview** API.
@_spi(SwiftLocalStorageSync)
public struct PendingSyncChange: Sendable, Hashable {
    public enum Operation: Sendable, Hashable {
        case upsert(payload: Data, schemaVersion: Int, modifiedAt: Date)
        case delete
    }

    /// The record's stable identity: `e|<storageTypeName>|<id>`.
    public let key: String
    public let typeName: String
    /// The DTO's `id`, as a string.
    public let id: String
    public let operation: Operation
    /// Echo it in the ``SyncAcknowledgement`` so a newer edit isn't cleared by an older push.
    public let revision: Int
    /// The remote tag of the version this change is based on, if the record was synced before.
    public let remoteTag: Data?
}

/// Confirms that a pending change reached the remote side.
@_spi(SwiftLocalStorageSync)
public struct SyncAcknowledgement: Sendable, Hashable {
    public let key: String
    public let revision: Int
    /// The remote side's new tag for the record (ignored for deletions).
    public let remoteTag: Data?

    public init(key: String, revision: Int, remoteTag: Data?) {
        self.key = key
        self.revision = revision
        self.remoteTag = remoteTag
    }
}

/// A change that arrived from the remote side.
@_spi(SwiftLocalStorageSync)
public struct RemoteSyncChange: Sendable, Hashable {
    public enum Operation: Sendable, Hashable {
        case upsert(payload: Data, schemaVersion: Int, modifiedAt: Date)
        case delete(deletedAt: Date)
    }

    public let key: String
    public let operation: Operation
    public let remoteTag: Data?

    public init(key: String, operation: Operation, remoteTag: Data?) {
        self.key = key
        self.operation = operation
        self.remoteTag = remoteTag
    }
}

/// What ``LocalStorageSync/apply(_:)`` did.
@_spi(SwiftLocalStorageSync)
public struct SyncApplyReport: Sendable, Hashable {
    /// Changes written or deleted locally (including conflicts settled for the remote side).
    public var applied = 0
    /// Changes that met a pending local change and went through the type's resolver.
    public var conflicts = 0
    /// Changes for types not registered in ``LocalStorageConfiguration/syncedTypes``.
    public var skipped = 0
    /// Remote payloads stored as-is because they could not be decoded (for example, newer versions).
    public var undecodable = 0

    public init() {}
}
