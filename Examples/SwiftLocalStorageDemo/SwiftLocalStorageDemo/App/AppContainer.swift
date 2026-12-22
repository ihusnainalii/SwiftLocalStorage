import Foundation
@_spi(SwiftLocalStorageSync) import SwiftLocalStorage

/// Composition root: the one place that knows every concrete type and wires the layers together.
@MainActor
final class AppContainer {
    /// For `@StoredQuery` views; everything else goes through the repositories.
    let storage: LocalStorage
    let logFeed: StorageLogFeed
    let settings: SettingsViewModel
    let catalog: CatalogViewModel
    let notes: NotesViewModel
    let inspector: InspectorViewModel
    let cloud: CloudSyncViewModel
    /// The Inspector's activity feed lives as long as the app, not just while its tab is visible.
    private var activityTask: Task<Void, Never>?

    init(
        storage: LocalStorage, logFeed: StorageLogFeed, api: any ProductAPI = FakeProductAPI(),
        cloudSync: (any CloudSyncService)? = nil
    ) {
        let productRepository = CachedProductRepository(storage: storage, api: api)
        let settingsRepository = LocalSettingsRepository(storage: storage)
        let noteRepository = LocalNoteRepository(storage: storage)
        let maintenanceRepository = LocalMaintenanceRepository(storage: storage)

        self.storage = storage
        self.logFeed = logFeed
        settings = SettingsViewModel(repository: settingsRepository)
        catalog = CatalogViewModel(
            loadCatalog: LoadCatalogUseCase(products: productRepository, settings: settingsRepository),
            repository: productRepository
        )
        notes = NotesViewModel(useCase: ManageNotesUseCase(repository: noteRepository))
        inspector = InspectorViewModel(repository: maintenanceRepository, logFeed: logFeed)
        cloud = CloudSyncViewModel(service: cloudSync ?? CloudKitSyncService(storage: storage, containerIdentifier: nil))
    }

    /// The real app: an on-disk store with debug logging routed into the Inspector.
    static func live() throws -> AppContainer {
        let logFeed = StorageLogFeed()
        var configuration = LocalStorageConfiguration(
            name: "SwiftLocalStorageDemo", logger: logFeed.logger, logLevel: .debug,
            migrations: StorageMigrations.all
        )
        configuration.syncedTypes = [Note.self]
        let storage = try LocalStorage(configuration: configuration)
        let cloudSync = CloudKitSyncService(
            storage: storage, containerIdentifier: CloudKitSyncService.bundledContainerIdentifier)
        return AppContainer(storage: storage, logFeed: logFeed, cloudSync: cloudSync)
    }

    /// SwiftUI previews: an in-memory store and an instant fake API.
    static func preview() -> AppContainer {
        let logFeed = StorageLogFeed()
        // In-memory SwiftData never touches disk; opening it does not fail in practice.
        let storage = try! LocalStorage(configuration: .init(
            isStoredInMemoryOnly: true, logger: logFeed.logger, logLevel: .debug,
            migrations: StorageMigrations.all
        ))
        return AppContainer(storage: storage, logFeed: logFeed, api: FakeProductAPI(latency: .zero))
    }

    /// First-launch work: settings, launch bookkeeping, initial data.
    func start() async {
        activityTask = Task { [inspector] in await inspector.observe() }
        await settings.load()
        await catalog.load()
        await inspector.refresh()
        await cloud.load()
    }
}
