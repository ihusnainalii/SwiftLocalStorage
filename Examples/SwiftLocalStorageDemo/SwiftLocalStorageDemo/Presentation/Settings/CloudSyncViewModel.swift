import Foundation
import Observation

/// The Settings "iCloud sync" section: a toggle, a status line and "Sync now".
@MainActor @Observable
final class CloudSyncViewModel {
    private(set) var isEnabled = false
    private(set) var status = CloudSyncStatus.off
    var errorMessage: String?

    private let service: any CloudSyncService
    private var statusTask: Task<Void, Never>?

    init(service: any CloudSyncService) {
        self.service = service
    }

    var isConfigured: Bool { service.isConfigured }

    var statusText: String {
        switch status {
        case .off: isConfigured ? "Off" : "Not configured (see ICLOUD-TESTING.md)"
        case .syncing: "Syncing…"
        case .upToDate: "Up to date"
        case .failed(let message): "Failed: \(message)"
        case .accountChanged(let change): "iCloud account changed (\(change))"
        }
    }

    /// Restores the saved preference and follows status changes for the app's lifetime.
    func load() async {
        guard service.isConfigured else { return }
        let updates = service.statusUpdates()
        statusTask = Task { [weak self] in
            for await status in updates { self?.status = status }
        }
        if await service.isEnabled() { await setEnabled(true) }
    }

    func setEnabled(_ enabled: Bool) async {
        guard service.isConfigured else { return }
        isEnabled = enabled
        await service.setEnabled(enabled)
        if !enabled { status = .off }
    }

    func syncNow() async {
        do { try await service.syncNow() } catch { errorMessage = describe(error) }
    }
}
