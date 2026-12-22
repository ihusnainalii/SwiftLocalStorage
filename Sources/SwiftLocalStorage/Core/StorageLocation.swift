import Foundation

/// Where an on-disk store lives. Ignored by in-memory stores.
///
/// Use ``appGroup(_:)`` to share a store with widgets and extensions. One process should write
/// (normally the app) and the others read: change events don't cross processes, and changing the
/// location opens a new, empty store rather than moving the old one.
public enum StorageLocation: Sendable, Hashable {
    /// SwiftData's default: the app group container when the app has the App Groups entitlement,
    /// otherwise the app's Application Support folder.
    case automatic
    /// The container of the app group with this identifier, for example `"group.com.example.app"`.
    case appGroup(String)
    /// The file `<name>.store` in this folder, which is created if needed.
    case directory(URL)
}

/// Why a ``StorageLocation`` could not be used; the underlying error of
/// ``LocalStorageError/containerInitializationFailed(underlying:)``.
public enum StorageLocationError: Error, Sendable, Hashable {
    /// The app group has no container, usually because the entitlement is missing.
    case appGroupUnavailable(String)
    /// ``StorageLocation/directory(_:)`` needs a file URL.
    case notAFileURL(URL)
}
