import Foundation
@_spi(SwiftLocalStorageSync) import SwiftLocalStorage
@_spi(SwiftLocalStorageSync) import SwiftLocalStorageCloudKit

// Notes are user data, so they sync; products are a cache and stay on the device.
extension Note: LocalStorageSyncable {}

/// iCloud sync through `CloudKitSyncAdapter`. Without a container identifier (the default build)
/// it reports itself as not configured and never touches CloudKit.
final class CloudKitSyncService: CloudSyncService {
    private static let enabledKey = "cloudSync.enabled"

    private let storage: LocalStorage
    private let adapter: CloudKitSyncAdapter?

    var isConfigured: Bool { adapter != nil }

    init(storage: LocalStorage, containerIdentifier: String?) {
        self.storage = storage
        adapter = containerIdentifier.flatMap { $0.isEmpty ? nil : $0 }.map {
            CloudKitSyncAdapter(storage: storage, containerIdentifier: $0)
        }
    }

    /// The container identifier from the `SLSCloudKitContainer` Info.plist key, if set.
    static var bundledContainerIdentifier: String? {
        Bundle.main.object(forInfoDictionaryKey: "SLSCloudKitContainer") as? String
    }

    func isEnabled() async -> Bool {
        (try? await storage.get(Bool.self, forKey: Self.enabledKey)) ?? false
    }

    func setEnabled(_ enabled: Bool) async {
        guard let adapter else { return }
        try? await storage.set(enabled, forKey: Self.enabledKey)
        if enabled { await adapter.start() } else { await adapter.stop() }
    }

    func syncNow() async throws {
        try await adapter?.syncNow()
    }

    func statusUpdates() -> AsyncStream<CloudSyncStatus> {
        guard let events = adapter?.events else { return AsyncStream { $0.finish() } }
        return AsyncStream { continuation in
            let task = Task {
                for await event in events { continuation.yield(Self.status(for: event)) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func status(for event: CloudKitSyncEvent) -> CloudSyncStatus {
        switch event {
        case .syncing: .syncing
        case .upToDate: .upToDate
        case .failed(let error): .failed(String(describing: error))
        case .accountChanged(let change): .accountChanged(String(describing: change))
        }
    }
}
