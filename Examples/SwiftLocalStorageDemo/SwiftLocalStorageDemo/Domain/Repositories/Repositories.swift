import Foundation

// Repository contracts. Domain owns these; the Data layer implements them.

protocol ProductRepository: Sendable {
    /// Cache-first unless `forceRefresh`: live cached products win, otherwise fetch and cache.
    func catalog(forceRefresh: Bool, lifetime: AppSettings.CacheLifetime) async throws -> CatalogSnapshot
    /// Page `page` (1-based) of cached products, optionally only one category, optionally by price.
    func cachedPage(_ page: Int, size: Int, category: String?, sortedByPrice: Bool) async throws -> ProductPage
    func delete(_ products: [Product]) async throws
    func clearCache() async throws
}

protocol NoteRepository: Sendable {
    func all() async throws -> [Note]
    /// The notes matching `filter`, then again after every change.
    func observe(_ filter: NoteFilter) -> AsyncThrowingStream<[Note], any Error>
    func save(_ note: Note) async throws
    func delete(_ notes: [Note]) async throws
}

protocol SettingsRepository: Sendable {
    func load() async throws -> AppSettings
    func save(_ settings: AppSettings) async throws
    /// Increments and returns the launch counter, remembering the previous launch date.
    func recordLaunch(at date: Date) async throws -> LaunchInfo
}

protocol MaintenanceRepository: Sendable {
    func stats() async throws -> StorageStats
    /// Returns how many records were removed.
    func removeExpired() async throws -> Int
    func removeAll() async throws
    /// Every change to products and notes as it happens.
    func activity() -> AsyncStream<StorageActivity>
}

/// Optional iCloud sync of user data (notes). Cached data never syncs.
protocol CloudSyncService: Sendable {
    /// Whether the app was built with an iCloud container (see ICLOUD-TESTING.md).
    var isConfigured: Bool { get }
    func isEnabled() async -> Bool
    func setEnabled(_ enabled: Bool) async
    func syncNow() async throws
    /// Status changes while sync runs.
    func statusUpdates() -> AsyncStream<CloudSyncStatus>
}
