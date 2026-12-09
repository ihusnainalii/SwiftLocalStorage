import CloudKit
import Foundation

/// What the coordinator needs from `CKSyncEngine`: a seam so all adapter logic is testable
/// without iCloud.
protocol SyncEngineDriver: Sendable {
    func addPendingSaves(_ ids: [CKRecord.ID]) async
    func addPendingDeletes(_ ids: [CKRecord.ID]) async
    func addPendingZoneSave(_ zone: CKRecordZone) async
    func fetchChanges() async throws
    func sendChanges() async throws
}

/// The production driver, backed by a real `CKSyncEngine`.
struct CKSyncEngineDriver: SyncEngineDriver {
    let engine: CKSyncEngine

    func addPendingSaves(_ ids: [CKRecord.ID]) async {
        guard !ids.isEmpty else { return }
        engine.state.add(pendingRecordZoneChanges: ids.map { .saveRecord($0) })
    }

    func addPendingDeletes(_ ids: [CKRecord.ID]) async {
        guard !ids.isEmpty else { return }
        engine.state.add(pendingRecordZoneChanges: ids.map { .deleteRecord($0) })
    }

    func addPendingZoneSave(_ zone: CKRecordZone) async {
        engine.state.add(pendingDatabaseChanges: [.saveZone(zone)])
    }

    func fetchChanges() async throws { try await engine.fetchChanges() }
    func sendChanges() async throws { try await engine.sendChanges() }
}
