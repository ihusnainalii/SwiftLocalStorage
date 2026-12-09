import Foundation
@_spi(SwiftLocalStorageSync) import SwiftLocalStorage

/// What the CloudKit adapter is doing. **Preview** API.
@_spi(SwiftLocalStorageSync)
public enum CloudKitSyncEvent: Sendable {
    /// Fetching or sending changes.
    case syncing
    /// The last fetch or send finished.
    case upToDate
    /// A sync step failed. CloudKit retries on its own; local data is untouched.
    case failed(any Error)
    /// The device's iCloud account changed. On sign-out or a switch the adapter cleared its sync
    /// state (local records are kept and queued again for the next account).
    case accountChanged(CloudKitAccountChange)
}

/// How the iCloud account changed. **Preview** API.
@_spi(SwiftLocalStorageSync)
public enum CloudKitAccountChange: Sendable, Equatable {
    case signedIn
    case signedOut
    case switched
}
