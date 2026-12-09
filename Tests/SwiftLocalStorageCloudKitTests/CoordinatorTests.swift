import CloudKit
import Foundation
import Testing
@_spi(SwiftLocalStorageTesting) @_spi(SwiftLocalStorageSync) import SwiftLocalStorage
@_spi(SwiftLocalStorageSync) @testable import SwiftLocalStorageCloudKit

/// Records what the coordinator asks of the engine.
actor FakeDriver: SyncEngineDriver {
    private(set) var saves: [CKRecord.ID] = []
    private(set) var deletes: [CKRecord.ID] = []
    private(set) var zoneSaves = 0
    private(set) var fetches = 0
    private(set) var sends = 0

    func addPendingSaves(_ ids: [CKRecord.ID]) { saves += ids }
    func addPendingDeletes(_ ids: [CKRecord.ID]) { deletes += ids }
    func addPendingZoneSave(_ zone: CKRecordZone) { zoneSaves += 1 }
    func fetchChanges() { fetches += 1 }
    func sendChanges() { sends += 1 }
}

/// Collects emitted events.
final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [CloudKitSyncEvent] = []
    func append(_ event: CloudKitSyncEvent) { lock.withLock { events.append(event) } }
    var all: [CloudKitSyncEvent] { lock.withLock { events } }
    var failures: Int { all.filter { if case .failed = $0 { true } else { false } }.count }
}

@Suite("CloudKit coordinator")
struct CoordinatorTests {

    private func coordinator(
        _ storage: LocalStorage, log: EventLog = EventLog()
    ) async -> (
        CloudKitSyncCoordinator, FakeDriver
    ) {
        let coordinator = CloudKitSyncCoordinator(storage: storage, emit: { log.append($0) })
        let driver = FakeDriver()
        await coordinator.attach(driver)
        return (coordinator, driver)
    }

    /// Sends the current batch and has "CloudKit" accept all of it; returns the saved records.
    @discardableResult
    private func sendAll(_ coordinator: CloudKitSyncCoordinator) async -> [CKRecord] {
        let batch = await coordinator.nextBatch()
        await coordinator.handleSent(saved: batch.saves, deleted: batch.deletes, failedSaves: [], failedDeletes: [:])
        return batch.saves
    }

    private func title(_ storage: LocalStorage, _ id: String) async throws -> String? {
        try await storage.fetch(CloudNote.self, id: id)?.title
    }

    @Test("pending changes are seeded, sent and acknowledged")
    func sendAndAcknowledge() async throws {
        let storage = cloudDevice()
        try await storage.save([CloudNote(id: "a", title: "A"), CloudNote(id: "b", title: "B")])
        let (coordinator, driver) = await coordinator(storage)

        await coordinator.seedPending()
        #expect(await driver.zoneSaves == 1)
        #expect(Set(await driver.saves.map(\.recordName)) == ["e|CloudNote|a", "e|CloudNote|b"])

        let saved = await sendAll(coordinator)
        #expect(saved.count == 2)
        #expect(try await storage.sync.pendingChanges().isEmpty)

        // The next edit is based on CloudKit's version (system fields as the remote tag).
        try await storage.save(CloudNote(id: "a", title: "A2"))
        #expect(try await storage.sync.pendingChanges().first?.remoteTag != nil)
    }

    @Test("deletes are sent as record IDs and acknowledged")
    func deletes() async throws {
        let storage = cloudDevice()
        try await storage.save(CloudNote(id: "a", title: "A"))
        let (coordinator, driver) = await coordinator(storage)
        await sendAll(coordinator)

        try await storage.delete(CloudNote.self, id: "a")
        await coordinator.journalChanged()
        #expect(await driver.deletes.map(\.recordName) == ["e|CloudNote|a"])

        let batch = await coordinator.nextBatch()
        #expect(batch.saves.isEmpty)
        #expect(batch.deletes.map(\.recordName) == ["e|CloudNote|a"])
        await coordinator.handleSent(saved: [], deleted: batch.deletes, failedSaves: [], failedDeletes: [:])
        #expect(try await storage.sync.pendingChanges().isEmpty)
    }

    @Test("fetched records reach another device, and a device's own records are echoes")
    func fetch() async throws {
        let (phone, laptop) = (cloudDevice(), cloudDevice())
        try await phone.save(CloudNote(id: "a", title: "From phone"))
        let (phoneSync, _) = await coordinator(phone)
        let (laptopSync, _) = await coordinator(laptop)
        let saved = await sendAll(phoneSync)

        await laptopSync.handleFetched(modified: saved, deleted: [])
        #expect(try await title(laptop, "a") == "From phone")

        try await phone.save(CloudNote(id: "a", title: "Edited after push"))
        await phoneSync.handleFetched(modified: saved, deleted: [])  // its own earlier save
        #expect(try await title(phone, "a") == "Edited after push")
        #expect(try await phone.sync.pendingChanges().count == 1)

        await laptopSync.handleFetched(modified: [], deleted: [saved[0].recordID])
        #expect(try await title(laptop, "a") == nil)
    }

    @Test("a stale save merges the server version through the resolver")
    func serverRecordChanged() async throws {
        let (phone, laptop) = (cloudDevice(), cloudDevice())
        try await phone.save(CloudNote(id: "a", title: "Original"))
        let (phoneSync, phoneDriver) = await coordinator(phone)
        let (laptopSync, _) = await coordinator(laptop)
        // Offline records never get change tags, so stand in for CloudKit's first version with a
        // distinct tag on the phone; the server's later version then differs, as it would for real.
        let first = await phoneSync.nextBatch().saves
        try await phone.sync.acknowledge(
            try await phone.sync.pendingChanges().map {
                SyncAcknowledgement(key: $0.key, revision: $0.revision, remoteTag: Data("v1".utf8))
            })
        await laptopSync.handleFetched(modified: first, deleted: [])

        // The laptop saves first, later in time; the phone's older edit then fails as stale.
        try await phone.save(CloudNote(id: "a", title: "Phone edit"))
        try await Task.sleep(for: .milliseconds(20))
        try await laptop.save(CloudNote(id: "a", title: "Laptop edit"))
        let server = await sendAll(laptopSync)[0]

        let stale = await phoneSync.nextBatch().saves[0]
        let error = CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: server])
        await phoneSync.handleSent(saved: [], deleted: [], failedSaves: [(stale, error)], failedDeletes: [:])

        #expect(try await title(phone, "a") == "Laptop edit")  // newer remote wins by default
        #expect(try await phone.sync.pendingChanges().isEmpty)
        #expect(await phoneDriver.saves.isEmpty)  // nothing left to send

        // Now the phone edits later than the server version: its edit is kept and queued again,
        // based on the server's tag so the next save succeeds.
        try await Task.sleep(for: .milliseconds(20))
        try await phone.save(CloudNote(id: "a", title: "Phone edit (newest)"))
        let staleAgain = await phoneSync.nextBatch().saves[0]
        await phoneSync.handleSent(saved: [], deleted: [], failedSaves: [(staleAgain, error)], failedDeletes: [:])

        let pending = try await phone.sync.pendingChanges()
        #expect(try await title(phone, "a") == "Phone edit (newest)")
        #expect(pending.count == 1)
        #expect(pending.first?.remoteTag == CloudKitRecordMapper.systemFields(of: server))
        #expect(await phoneDriver.saves.map(\.recordName) == ["e|CloudNote|a"])
    }

    @Test("a missing zone is re-created and the record queued again")
    func zoneNotFound() async throws {
        let storage = cloudDevice()
        try await storage.save(CloudNote(id: "a", title: "A"))
        let (coordinator, driver) = await coordinator(storage)
        let record = await coordinator.nextBatch().saves[0]

        await coordinator.handleSent(
            saved: [], deleted: [], failedSaves: [(record, CKError(.zoneNotFound))], failedDeletes: [:])

        #expect(await driver.zoneSaves == 1)
        #expect(await driver.saves.map(\.recordName) == ["e|CloudNote|a"])
        #expect(try await storage.sync.pendingChanges().count == 1)
    }

    @Test("a record deleted on the server is created again from the local edit")
    func unknownItem() async throws {
        let storage = cloudDevice()
        try await storage.save(CloudNote(id: "a", title: "A"))
        let (coordinator, _) = await coordinator(storage)
        await sendAll(coordinator)
        try await storage.save(CloudNote(id: "a", title: "Edited"))
        let record = await coordinator.nextBatch().saves[0]

        await coordinator.handleSent(
            saved: [], deleted: [], failedSaves: [(record, CKError(.unknownItem))], failedDeletes: [:])

        let pending = try await storage.sync.pendingChanges()
        #expect(try await title(storage, "a") == "Edited")
        #expect(pending.count == 1)
        #expect(pending.first?.remoteTag == nil)  // the stale tag is dropped, so it is created fresh
    }

    @Test("other failures stay pending and are reported")
    func otherFailures() async throws {
        let storage = cloudDevice()
        try await storage.save([CloudNote(id: "a", title: "A"), CloudNote(id: "b", title: "B")])
        let log = EventLog()
        let (coordinator, _) = await coordinator(storage, log: log)
        await sendAll(coordinator)
        try await storage.delete(CloudNote.self, id: "a")
        try await storage.delete(CloudNote.self, id: "b")
        try await storage.save(CloudNote(id: "c", title: "C"))
        let batch = await coordinator.nextBatch()
        let ids = Dictionary(uniqueKeysWithValues: batch.deletes.map { ($0.recordName, $0) })

        await coordinator.handleSent(
            saved: [], deleted: [], failedSaves: [(batch.saves[0], CKError(.networkFailure))],
            failedDeletes: [
                try #require(ids["e|CloudNote|a"]): CKError(.unknownItem),  // already gone: done
                try #require(ids["e|CloudNote|b"]): CKError(.networkUnavailable),
            ])

        #expect(Set(try await storage.sync.pendingChanges().map(\.key)) == ["e|CloudNote|b", "e|CloudNote|c"])
        #expect(log.failures == 2)
    }

    @Test("engine state is saved and read back")
    func engineState() async throws {
        let storage = cloudDevice()
        let (coordinator, _) = await coordinator(storage)
        #expect(try await coordinator.savedEngineState() == nil)
        await coordinator.handleStateUpdate(Data("serialized".utf8))
        #expect(try await coordinator.savedEngineState() == Data("serialized".utf8))
    }

    @Test("an account switch clears sync state, keeps records and queues them again")
    func accountSwitch() async throws {
        let storage = cloudDevice()
        try await storage.save([CloudNote(id: "a", title: "A"), CloudNote(id: "b", title: "B")])
        let log = EventLog()
        let (coordinator, driver) = await coordinator(storage, log: log)
        await sendAll(coordinator)
        await coordinator.handleStateUpdate(Data("old account".utf8))

        await coordinator.handleAccountChange(.switched)

        #expect(try await coordinator.savedEngineState() == nil)
        #expect(try await storage.count(CloudNote.self) == 2)
        #expect(try await storage.sync.pendingChanges().count == 2)
        #expect(await driver.zoneSaves == 1)
        #expect(log.all.contains { if case .accountChanged(.switched) = $0 { true } else { false } })

        await coordinator.handleAccountChange(.signedOut)
        #expect(log.all.contains { if case .accountChanged(.signedOut) = $0 { true } else { false } })
        await coordinator.handleAccountChange(.signedIn)
        #expect(try await storage.sync.pendingChanges().count == 2)
    }

    @Test("a deletion of a record with a hashed name maps back to its key")
    func hashedDeletion() async throws {
        let (phone, laptop) = (cloudDevice(), cloudDevice())
        let longID = String(repeating: "z", count: 300)
        try await phone.save(CloudNote(id: longID, title: "Long"))
        let (phoneSync, _) = await coordinator(phone)
        let (laptopSync, _) = await coordinator(laptop)
        let saved = await sendAll(phoneSync)
        await laptopSync.handleFetched(modified: saved, deleted: [])
        #expect(try await title(laptop, longID) == "Long")

        await laptopSync.handleFetched(modified: [], deleted: [saved[0].recordID])
        #expect(try await title(laptop, longID) == nil)

        // The phone deletes its own long-keyed record; the tombstone goes out under the hash.
        try await phone.delete(CloudNote.self, id: longID)
        let batch = await phoneSync.nextBatch()
        #expect(batch.deletes == [saved[0].recordID])
        await phoneSync.handleSent(saved: [], deleted: batch.deletes, failedSaves: [], failedDeletes: [:])
        #expect(try await phone.sync.pendingChanges().isEmpty)
    }

    @Test("a detached coordinator ignores journal changes")
    func detached() async throws {
        let storage = cloudDevice()
        try await storage.save(CloudNote(id: "a", title: "A"))
        let (coordinator, driver) = await coordinator(storage)
        await coordinator.detach()
        await coordinator.journalChanged()
        #expect(await driver.saves.isEmpty)
    }

    @Test("a deleted zone starts over and re-uploads every local record")
    func zoneDeleted() async throws {
        let storage = cloudDevice()
        try await storage.save([CloudNote(id: "a", title: "A"), CloudNote(id: "b", title: "B")])
        let (coordinator, driver) = await coordinator(storage)
        await sendAll(coordinator)
        await coordinator.handleStateUpdate(Data("state".utf8))

        await coordinator.handleZoneDeleted()

        #expect(try await coordinator.savedEngineState() == nil)
        #expect(try await storage.sync.pendingChanges().count == 2)
        #expect(await driver.zoneSaves == 1)
        #expect(Set(await driver.saves.map(\.recordName)) == ["e|CloudNote|a", "e|CloudNote|b"])
    }
}
