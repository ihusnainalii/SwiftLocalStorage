import Foundation

/// A type whose records sync between devices through a sync adapter. **Preview** API.
///
/// Conformance requires a fixed ``LocalStorageNaming/storageTypeName``: the default name includes
/// the module, which differs between an app and its extensions, so records would not match up.
/// IDs must be unique across devices; use UUIDs, not auto-increment integers.
///
/// ```swift
/// extension Note: LocalStorageSyncable {
///     static var storageTypeName: String { "Note" }
/// }
/// ```
///
/// Register the type in ``LocalStorageConfiguration/syncedTypes``. Records saved with an
/// expiration never sync: cached data stays on the device.
@_spi(SwiftLocalStorageSync)
public protocol LocalStorageSyncable: LocalStorageNaming, Identifiable, Codable, Sendable {
    /// Settles a local change and a remote change to the same record. The default is
    /// ``SyncConflict/lastWriterWins``.
    static func resolve(_ conflict: SyncConflict<Self>) -> SyncResolution<Self>
}

@_spi(SwiftLocalStorageSync)
extension LocalStorageSyncable {
    public static func resolve(_ conflict: SyncConflict<Self>) -> SyncResolution<Self> {
        conflict.lastWriterWins
    }
}

/// A local change and a remote change to the same record, both made since the last sync.
@_spi(SwiftLocalStorageSync)
public struct SyncConflict<Value: Sendable>: Sendable {
    /// The local value, or `nil` if it was deleted locally.
    public let local: Value?
    /// The remote value, or `nil` if it was deleted remotely.
    public let remote: Value?
    /// The value both sides last agreed on, when known: the base for a three-way merge.
    public let base: Value?
    public let localModifiedAt: Date
    public let remoteModifiedAt: Date

    public init(local: Value?, remote: Value?, base: Value?, localModifiedAt: Date, remoteModifiedAt: Date) {
        self.local = local
        self.remote = remote
        self.base = base
        self.localModifiedAt = localModifiedAt
        self.remoteModifiedAt = remoteModifiedAt
    }

    /// The newer side wins; ties go to the remote so every device picks the same value. An edit
    /// beats a delete, because losing data is worse than bringing a record back.
    public var lastWriterWins: SyncResolution<Value> {
        switch (local, remote) {
        case (nil, nil): .delete
        case (nil, .some): .keepRemote
        case (.some, nil): .keepLocal
        case (.some, .some): localModifiedAt > remoteModifiedAt ? .keepLocal : .keepRemote
        }
    }
}

/// How a ``SyncConflict`` is settled.
@_spi(SwiftLocalStorageSync)
public enum SyncResolution<Value: Sendable>: Sendable {
    /// Keep the local value; it will be pushed again on top of the remote version.
    case keepLocal
    /// Take the remote value (or its deletion).
    case keepRemote
    /// Store this value and push it.
    case merged(Value)
    /// Delete the record on both sides.
    case delete
}
