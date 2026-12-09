import Foundation
import Testing
@_spi(SwiftLocalStorageTesting) import SwiftLocalStorage
@_spi(SwiftLocalStorageSync) import SwiftLocalStorageCloudKit
@testable import SwiftLocalStorageDemo

/// A controllable wall clock, so cache expiry is tested without waiting.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var now: Date { lock.withLock { current } }
    func advance(by seconds: TimeInterval) { lock.withLock { current += seconds } }
}

/// Real repositories over an in-memory store with an injected clock and an instant fake API.
@MainActor
struct Harness {
    let clock = TestClock()
    let storage: LocalStorage
    let api = FakeProductAPI(latency: .zero)

    init() throws {
        let clock = self.clock
        storage = try LocalStorage(
            configuration: .init(isStoredInMemoryOnly: true, migrations: StorageMigrations.all), now: { clock.now }
        )
    }

    var products: CachedProductRepository { CachedProductRepository(storage: storage, api: api) }
    var settings: LocalSettingsRepository { LocalSettingsRepository(storage: storage) }
    var notes: LocalNoteRepository { LocalNoteRepository(storage: storage) }
    var maintenance: LocalMaintenanceRepository { LocalMaintenanceRepository(storage: storage) }

    func catalogViewModel() -> CatalogViewModel {
        CatalogViewModel(loadCatalog: LoadCatalogUseCase(products: products, settings: settings), repository: products)
    }
}

@MainActor
@Suite("Catalog: cache-first")
struct CatalogTests {

    @Test("first load hits the network, the next is a cache hit, refresh hits the network again")
    func cacheFirst() async throws {
        let harness = try Harness()
        let viewModel = harness.catalogViewModel()

        await viewModel.load()
        #expect(viewModel.snapshot?.source == .network)
        #expect(viewModel.products.count == CatalogViewModel.pageSize)
        #expect(viewModel.totalCount == 10)

        await viewModel.load()
        #expect(viewModel.snapshot?.source == .cache)
        #expect(await harness.api.requestCount == 1)

        await viewModel.load(forceRefresh: true)
        #expect(viewModel.snapshot?.source == .network)
        #expect(await harness.api.requestCount == 2)
    }

    @Test("an expired cache is refetched")
    func expiry() async throws {
        let harness = try Harness()
        let viewModel = harness.catalogViewModel()
        let lifetime = TimeInterval(try #require(AppSettings().cacheLifetime.seconds))
        await viewModel.load()
        #expect(viewModel.snapshot?.expiresAt == harness.clock.now + lifetime)

        harness.clock.advance(by: lifetime + 1)
        await viewModel.load()

        #expect(viewModel.snapshot?.source == .network)
        #expect(await harness.api.requestCount == 2)
    }

    @Test("\"never\" lifetime keeps the cache indefinitely")
    func neverExpires() async throws {
        let harness = try Harness()
        try await harness.settings.save(AppSettings(cacheLifetime: .never))
        let viewModel = harness.catalogViewModel()
        await viewModel.load()

        harness.clock.advance(by: 86_400 * 365)
        await viewModel.load()

        #expect(viewModel.snapshot?.source == .cache)
        #expect(viewModel.snapshot?.expiresAt == nil)
    }

    @Test("sort by price orders across pages, not just within the loaded ones")
    func sorting() async throws {
        let harness = try Harness()
        try await harness.settings.save(AppSettings(sortByPrice: true))
        let viewModel = harness.catalogViewModel()

        await viewModel.load()
        while viewModel.hasNextPage { await viewModel.loadNextPage() }

        let prices = viewModel.products.map(\.price)
        #expect(prices.count == 10)
        #expect(prices == prices.sorted())
    }

    @Test("category filter and price order combine in the store")
    func filteredAndSorted() async throws {
        let harness = try Harness()
        try await harness.settings.save(AppSettings(sortByPrice: true))
        let viewModel = harness.catalogViewModel()
        await viewModel.load()

        await viewModel.select(category: "Audio")

        #expect(viewModel.products.map(\.category) == ["Audio", "Audio"])
        #expect(viewModel.products.map(\.price) == viewModel.products.map(\.price).sorted())
    }

    @Test("pages load 4 at a time until the end")
    func paging() async throws {
        let harness = try Harness()
        let viewModel = harness.catalogViewModel()
        await viewModel.load()
        #expect(viewModel.hasNextPage)

        await viewModel.loadNextPage()
        #expect(viewModel.products.count == 8)
        await viewModel.loadNextPage()
        #expect(viewModel.products.map(\.id) == Array(1...10))
        #expect(!viewModel.hasNextPage)

        await viewModel.loadNextPage()                             // no-op at the end
        #expect(viewModel.products.count == 10)
        #expect(await harness.api.requestCount == 1)               // paging never hits the network
    }

    @Test("category filter narrows the pages")
    func categoryFilter() async throws {
        let harness = try Harness()
        let viewModel = harness.catalogViewModel()
        await viewModel.load()
        #expect(viewModel.categories.contains("Audio"))

        await viewModel.select(category: "Accessories")
        #expect(viewModel.products.map(\.name) == ["Mechanical Keyboard", "Wireless Mouse"])
        #expect(viewModel.totalCount == 2)
        #expect(!viewModel.hasNextPage)

        await viewModel.select(category: nil)
        #expect(viewModel.totalCount == 10)
    }

    @Test("deleting and clearing the cache")
    func deletion() async throws {
        let harness = try Harness()
        let viewModel = harness.catalogViewModel()
        await viewModel.load()

        await viewModel.delete(at: [0, 1])
        #expect(viewModel.products.count == 2)
        #expect(viewModel.totalCount == 8)
        #expect(try await harness.maintenance.stats().liveProducts == 8)

        await viewModel.clearCache()
        #expect(viewModel.snapshot == nil)
        #expect(try await harness.maintenance.stats().liveProducts == 0)
    }
}

/// Waits (up to 2 s) for main-actor state driven by a live stream to satisfy `condition`.
@MainActor
func eventually(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<200 where !condition() {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(condition())
}

@MainActor
@Suite("Notes (live query)")
struct NotesTests {

    /// A view model with `observe()` running, as the Notes tab's `.task` does.
    private func observed(_ harness: Harness) -> (NotesViewModel, Task<Void, Never>) {
        let viewModel = NotesViewModel(useCase: ManageNotesUseCase(repository: harness.notes))
        return (viewModel, Task { await viewModel.observe() })
    }

    @Test("saves, pins and deletes appear without reloading; pinned first, then newest")
    func liveOrdering() async throws {
        let harness = try Harness()
        let (viewModel, observation) = observed(harness)
        defer { observation.cancel() }
        let old = Note(title: "Old", createdAt: .distantPast)
        let new = Note(title: "New", createdAt: .now)

        await viewModel.save(old)
        await viewModel.save(new)
        try await eventually { viewModel.notes.map(\.title) == ["New", "Old"] }

        await viewModel.togglePin(old)
        try await eventually { viewModel.notes.map(\.title) == ["Old", "New"] }

        await viewModel.delete(at: [0])
        try await eventually { viewModel.notes.map(\.title) == ["New"] }
    }

    @Test("writes from elsewhere show up too")
    func externalWrites() async throws {
        let harness = try Harness()
        let (viewModel, observation) = observed(harness)
        defer { observation.cancel() }

        try await harness.notes.save(Note(title: "From another screen"))

        try await eventually { viewModel.notes.map(\.title) == ["From another screen"] }
    }

    @Test("search matches title prefixes in any case, inside the store")
    func searchByPrefix() async throws {
        let harness = try Harness()
        let (viewModel, observation) = observed(harness)
        defer { observation.cancel() }
        for title in ["Groceries", "grocery list", "Gym plan", "Ideas"] {
            await viewModel.save(Note(title: title))
        }
        try await eventually { viewModel.notes.count == 4 }

        viewModel.filter.titlePrefix = "GROC"
        let filtered = Task { await viewModel.observe() }  // what `.task(id: filter)` does
        defer { filtered.cancel() }

        try await eventually { Set(viewModel.notes.map(\.title)) == ["Groceries", "grocery list"] }
    }

    @Test("the priority filter and search combine, and new matches appear live")
    func priorityFilterIsLive() async throws {
        let harness = try Harness()
        try await harness.notes.save(Note(title: "Plan A", priority: .high))
        try await harness.notes.save(Note(title: "Plan B", priority: .low))
        try await harness.notes.save(Note(title: "Other", priority: .high))
        let viewModel = NotesViewModel(useCase: ManageNotesUseCase(repository: harness.notes))
        viewModel.filter = NoteFilter(titlePrefix: "plan", priorities: [.high])
        let observation = Task { await viewModel.observe() }
        defer { observation.cancel() }

        try await eventually { viewModel.notes.map(\.title) == ["Plan A"] }

        try await harness.notes.save(Note(title: "Plan C", priority: .high))
        try await eventually { Set(viewModel.notes.map(\.title)) == ["Plan A", "Plan C"] }
    }

    @Test("filters map to hasPrefix and oneOf, and an empty filter adds no conditions")
    func filterConditions() {
        #expect(LocalNoteRepository.conditions(for: NoteFilter()).isEmpty)
        #expect(
            LocalNoteRepository.conditions(for: NoteFilter(titlePrefix: "  Gro ", priorities: [.normal, .high]))
                == [.hasPrefix("title", "gro"), .oneOf("priority", ["high", "normal"])]
        )
    }

    @Test("at least one priority always stays selected")
    @MainActor
    func priorityToggleKeepsOne() throws {
        let viewModel = NotesViewModel(useCase: ManageNotesUseCase(repository: try Harness().notes))
        viewModel.togglePriority(.low)
        viewModel.togglePriority(.normal)
        viewModel.togglePriority(.high)
        #expect(viewModel.filter.priorities == [.high])
        viewModel.togglePriority(.low)
        #expect(viewModel.filter.priorities == [.low, .high])
        #expect(viewModel.filter.isActive)
    }

    @Test("notes stored before titles were indexed are found by search")
    func legacyNotesAreReindexed() async throws {
        let harness = try Harness()
        /// The same stored type, as builds before 1.1 saved it: no index values.
        struct UnindexedNote: Codable, Identifiable, Sendable, LocalStorageNaming, LocalStorageVersioned {
            static var storageTypeName: String { "Note" }
            static var storageVersion: Int { 2 }
            let id: UUID
            var title: String
            var body: String
            var isPinned: Bool
            var createdAt: Date
            var priority: Note.Priority
        }
        try await harness.storage.save(
            UnindexedNote(id: UUID(), title: "Old idea", body: "", isPinned: false, createdAt: .now, priority: .normal))

        let viewModel = NotesViewModel(useCase: ManageNotesUseCase(repository: harness.notes))
        viewModel.filter.titlePrefix = "old"
        let observation = Task { await viewModel.observe() }
        defer { observation.cancel() }

        try await eventually { viewModel.notes.map(\.title) == ["Old idea"] }
    }

    @Test("notes saved by earlier builds (no priority) migrate to v2 on read")
    func migratesLegacyNotes() async throws {
        /// Exactly what demo builds before 0.5 stored under "Note".
        struct LegacyNote: Codable, Identifiable, Sendable, LocalStorageNaming {
            static var storageTypeName: String { "Note" }
            let id: UUID
            var title: String
            var body: String
            var isPinned: Bool
            var createdAt: Date
        }
        let harness = try Harness()
        let legacy = LegacyNote(id: UUID(), title: "From 0.4", body: "", isPinned: true, createdAt: .distantPast)
        try await harness.storage.save(legacy)
        #expect(try await harness.storage.metadata(Note.self, id: legacy.id)?.version == 1)

        let notes = try await harness.notes.all()

        #expect(notes.map(\.title) == ["From 0.4"])
        #expect(notes.first?.priority == .normal)
        #expect(notes.first?.isPinned == true)
        #expect(try await harness.storage.metadata(Note.self, id: legacy.id)?.version == 2)
    }

    @Test("an empty title is rejected and nothing is saved")
    func validation() async throws {
        let harness = try Harness()
        let viewModel = NotesViewModel(useCase: ManageNotesUseCase(repository: harness.notes))

        await viewModel.save(Note(title: "   "))

        #expect(viewModel.errorMessage == "A note needs a title.")
        #expect(try await harness.notes.all().isEmpty)
    }
}

@MainActor
@Suite("Settings & maintenance")
struct SettingsTests {

    @Test("settings round-trip through key-value storage")
    func persistence() async throws {
        let harness = try Harness()
        let viewModel = SettingsViewModel(repository: harness.settings)
        await viewModel.load()

        viewModel.settings.appearance = .dark
        viewModel.settings.cacheLifetime = .fiveMinutes
        await viewModel.flush()

        #expect(try await harness.settings.load() == AppSettings(appearance: .dark, cacheLifetime: .fiveMinutes))
    }

    @Test("launches are counted and the previous launch remembered")
    func launches() async throws {
        let harness = try Harness()
        let first = try await harness.settings.recordLaunch(at: Date(timeIntervalSince1970: 100))
        let second = try await harness.settings.recordLaunch(at: Date(timeIntervalSince1970: 200))

        #expect(first == LaunchInfo(count: 1, previousLaunch: nil))
        #expect(second == LaunchInfo(count: 2, previousLaunch: Date(timeIntervalSince1970: 100)))
    }

    @Test("the Inspector follows live changes and refreshes counts")
    func activityFeed() async throws {
        let harness = try Harness()
        let viewModel = InspectorViewModel(repository: harness.maintenance, logFeed: StorageLogFeed())
        let observation = Task { await viewModel.observe() }
        defer { observation.cancel() }
        // The feed subscribes inside the task; write warm-ups until it has demonstrably started.
        let warmUp = Note(title: "warm-up")
        while viewModel.activity.isEmpty {
            try await harness.notes.save(warmUp)
            try await Task.sleep(for: .milliseconds(10))
        }
        try await harness.notes.delete([warmUp])
        try await eventually { viewModel.activity.first?.kind == .deleted }

        let note = Note(title: "Hello")
        try await harness.notes.save(note)
        try await harness.notes.delete([note])

        try await eventually { viewModel.activity.first?.detail == "Hello" && viewModel.activity.first?.kind == .deleted }
        #expect(viewModel.activity.prefix(2).map(\.kind) == [.deleted, .inserted])
        #expect(viewModel.activity.prefix(2).map(\.detail) == ["Hello", "Hello"])
        try await eventually { viewModel.stats.notes == 0 }
    }

    @Test("remove expired and delete all")
    func maintenance() async throws {
        let harness = try Harness()
        let viewModel = InspectorViewModel(repository: harness.maintenance, logFeed: StorageLogFeed())
        await harness.catalogViewModel().load()
        try await harness.notes.save(Note(title: "Keep"))

        harness.clock.advance(by: 3_600)
        await viewModel.removeExpired()
        #expect(viewModel.statusMessage == "Removed 10 expired records.")
        #expect(viewModel.stats == StorageStats(liveProducts: 0, notes: 1))

        await viewModel.deleteAll()
        #expect(viewModel.stats == StorageStats(liveProducts: 0, notes: 0))
    }
}

/// A sync service that records calls and lets a test push status updates.
final class FakeCloudSync: CloudSyncService, @unchecked Sendable {
    let isConfigured: Bool
    private let lock = NSLock()
    private var enabled: Bool
    private(set) var setCalls: [Bool] = []
    private(set) var syncNowCalls = 0
    let (stream, continuation) = AsyncStream.makeStream(of: CloudSyncStatus.self)

    init(isConfigured: Bool = true, enabled: Bool = false) {
        self.isConfigured = isConfigured
        self.enabled = enabled
    }

    func isEnabled() async -> Bool { lock.withLock { enabled } }
    func setEnabled(_ enabled: Bool) async { lock.withLock { self.enabled = enabled; setCalls.append(enabled) } }
    func syncNow() async throws { lock.withLock { syncNowCalls += 1 } }
    func statusUpdates() -> AsyncStream<CloudSyncStatus> { stream }
}

@MainActor
@Suite("iCloud sync (settings)")
struct CloudSyncTests {

    @Test("a build without a container keeps sync off and explains why")
    func notConfigured() async {
        let service = FakeCloudSync(isConfigured: false)
        let viewModel = CloudSyncViewModel(service: service)
        await viewModel.load()
        await viewModel.setEnabled(true)

        #expect(!viewModel.isConfigured)
        #expect(!viewModel.isEnabled)
        #expect(service.setCalls.isEmpty)
        #expect(viewModel.statusText.contains("Not configured"))
    }

    @Test("the toggle starts and stops sync, and the choice is restored at launch")
    func toggle() async {
        let service = FakeCloudSync(enabled: true)
        let viewModel = CloudSyncViewModel(service: service)
        await viewModel.load()
        #expect(viewModel.isEnabled)
        #expect(service.setCalls == [true])

        await viewModel.setEnabled(false)
        #expect(!viewModel.isEnabled)
        #expect(viewModel.statusText == "Off")
        #expect(service.setCalls == [true, false])
    }

    @Test("status updates and Sync now reach the screen")
    func status() async throws {
        let service = FakeCloudSync()
        let viewModel = CloudSyncViewModel(service: service)
        await viewModel.load()
        await viewModel.setEnabled(true)

        service.continuation.yield(.syncing)
        try await eventually { viewModel.statusText == "Syncing…" }
        service.continuation.yield(.upToDate)
        try await eventually { viewModel.statusText == "Up to date" }
        service.continuation.yield(.failed("offline"))
        try await eventually { viewModel.statusText == "Failed: offline" }

        await viewModel.syncNow()
        #expect(service.syncNowCalls == 1)
    }

    @Test("the real service without a container never touches CloudKit")
    func unconfiguredService() async throws {
        let harness = try Harness()
        let service = CloudKitSyncService(storage: harness.storage, containerIdentifier: "")
        #expect(!service.isConfigured)
        await service.setEnabled(true)
        #expect(await service.isEnabled() == false)
        try await service.syncNow()
        var updates = service.statusUpdates().makeAsyncIterator()
        #expect(await updates.next() == nil)
        #expect(CloudKitSyncService.status(for: .upToDate) == .upToDate)
    }
}
