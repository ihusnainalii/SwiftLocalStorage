import Foundation
import SwiftData
import Testing
@_spi(SwiftLocalStorageTesting) @_spi(SwiftLocalStorageSync) @testable import SwiftLocalStorage

/// A synced type with the default resolver (last writer wins, edit beats delete).
struct SyncNote: Codable, Identifiable, Sendable, Equatable, LocalStorageSyncable {
    static var storageTypeName: String { "SyncNote" }
    let id: UUID
    var title: String
    var tags: [String] = []
}

/// A synced type that merges concurrent edits: the newer title, and the union of the tags.
struct MergingNote: Codable, Identifiable, Sendable, Equatable, LocalStorageSyncable {
    static var storageTypeName: String { "MergingNote" }
    let id: UUID
    var title: String
    var tags: [String]

    static func resolve(_ conflict: SyncConflict<MergingNote>) -> SyncResolution<MergingNote> {
        guard let local = conflict.local, let remote = conflict.remote else { return conflict.lastWriterWins }
        var merged = conflict.localModifiedAt > conflict.remoteModifiedAt ? local : remote
        merged.tags = Array(Set(local.tags).union(remote.tags)).sorted()
        return .merged(merged)
    }
}

/// A synced type that lets deletes win over edits.
struct DeletableNote: Codable, Identifiable, Sendable, Equatable, LocalStorageSyncable {
    static var storageTypeName: String { "DeletableNote" }
    let id: UUID
    var title: String

    static func resolve(_ conflict: SyncConflict<DeletableNote>) -> SyncResolution<DeletableNote> {
        conflict.local == nil || conflict.remote == nil ? .delete : conflict.lastWriterWins
    }
}

/// A synced type whose resolver deletes a record everywhere when the remote side archived it.
struct ArchivableNote: Codable, Identifiable, Sendable, Equatable, LocalStorageSyncable {
    static var storageTypeName: String { "ArchivableNote" }
    let id: UUID
    var title: String

    static func resolve(_ conflict: SyncConflict<ArchivableNote>) -> SyncResolution<ArchivableNote> {
        conflict.remote?.title == "archive" ? .delete : conflict.lastWriterWins
    }
}

@Suite("Sync")
struct SyncTests {

    typealias Engine = EngineContractTests.Engine

    /// A device: a store that syncs the three note types, with its own clock.
    private func device(_ engine: Engine, clock: TestDateClock = TestDateClock()) throws -> LocalStorage {
        var configuration = LocalStorageConfiguration.inMemory
        configuration.syncedTypes = [SyncNote.self, MergingNote.self, DeletableNote.self, ArchivableNote.self]
        return switch engine {
        case .swiftData: try LocalStorage(configuration: configuration, now: { clock.now })
        case .inMemory: LocalStorage(configuration: configuration, engine: InMemoryStorageEngine(), now: { clock.now })
        }
    }

    private func key(_ note: SyncNote) -> String { StorageKey.entity(typeName: "SyncNote", id: note.id.uuidString) }

    // MARK: - Journal

    @Test("saves of a synced type are journaled once per record, with rising revisions", arguments: Engine.allCases)
    func journalCoalesces(engine: Engine) async throws {
        let storage = try device(engine)
        var note = SyncNote(id: UUID(), title: "One")
        try await storage.save(note)
        let first = try #require(try await storage.sync.pendingChanges().first)

        note.title = "Two"
        try await storage.save(note)
        let pending = try await storage.sync.pendingChanges()

        #expect(pending.count == 1)
        #expect(pending[0].key == key(note))
        #expect(pending[0].typeName == "SyncNote")
        #expect(pending[0].id == note.id.uuidString)
        #expect(pending[0].revision > first.revision)
        #expect(pending[0].remoteTag == nil)
        guard case .upsert(let payload, let version, _) = pending[0].operation else {
            Issue.record("expected an upsert")
            return
        }
        #expect(version == 1)
        #expect(try JSONDecoder().decode(SyncNote.self, from: payload) == note)
    }

    @Test("unsynced types, expiring saves and key-value entries never enter the journal", arguments: Engine.allCases)
    func localOnlyData(engine: Engine) async throws {
        let storage = try device(engine)
        try await storage.save(User.make())
        try await storage.save(SyncNote(id: UUID(), title: "Cached"), expiration: .hours(1))
        try await storage.set("value", forKey: "flag")

        #expect(try await storage.sync.pendingChanges().isEmpty)
    }

    @Test("deleting a record that was never synced leaves no tombstone", arguments: Engine.allCases)
    func deleteBeforeSync(engine: Engine) async throws {
        let storage = try device(engine)
        let note = SyncNote(id: UUID(), title: "Draft")
        try await storage.save(note)
        try await storage.delete(SyncNote.self, id: note.id)

        #expect(try await storage.sync.pendingChanges().isEmpty)
    }

    @Test("an acknowledgement for an older revision keeps the newer edit pending", arguments: Engine.allCases)
    func ackRace(engine: Engine) async throws {
        let storage = try device(engine)
        var note = SyncNote(id: UUID(), title: "One")
        try await storage.save(note)
        let pushed = try #require(try await storage.sync.pendingChanges().first)

        note.title = "Edited while pushing"
        try await storage.save(note)
        try await storage.sync.acknowledge([
            SyncAcknowledgement(key: pushed.key, revision: pushed.revision, remoteTag: Data("1".utf8))
        ])

        let pending = try await storage.sync.pendingChanges()
        #expect(pending.count == 1)
        #expect(pending[0].revision > pushed.revision)
    }

    @Test("records saved before sync was enabled can be queued", arguments: Engine.allCases)
    func enqueueExisting(engine: Engine) async throws {
        let storage = try device(engine)
        // As if saved by a build without sync: straight to the engine, unjournaled.
        let old = SyncNote(id: UUID(), title: "Old")
        try await storage.engine.upsert(
            [RecordWrite(key: key(old), kind: .entity, typeName: "SyncNote", payload: try storage.encode(old))],
            now: Date())
        try await storage.save(SyncNote(id: UUID(), title: "New"))

        #expect(try await storage.sync.enqueueExisting(SyncNote.self) == 1)
        #expect(try await storage.sync.pendingChanges().count == 2)
        #expect(try await storage.sync.enqueueExisting(SyncNote.self) == 0)
    }

    @Test("adapter state round-trips and removeAll is a local reset", arguments: Engine.allCases)
    func stateAndReset(engine: Engine) async throws {
        let storage = try device(engine)
        try await storage.sync.setState(Data("cursor-7".utf8), named: "test")
        #expect(try await storage.sync.state(named: "test") == Data("cursor-7".utf8))
        try await storage.sync.setState(Data("cursor-8".utf8), named: "test")
        #expect(try await storage.sync.state(named: "test") == Data("cursor-8".utf8))
        try await storage.save(SyncNote(id: UUID(), title: "Pending"))

        try await storage.removeAll()

        #expect(try await storage.sync.state(named: "test") == nil)
        #expect(try await storage.sync.pendingChanges().isEmpty)
        try await storage.sync.setState(Data("x".utf8), named: "gone")
        try await storage.sync.setState(nil, named: "gone")
        #expect(try await storage.sync.state(named: "gone") == nil)
    }

    // MARK: - Two devices

    @Test("a record created on one device reaches the other", arguments: Engine.allCases)
    func createThenPull(engine: Engine) async throws {
        let (server, phone, laptop) = (SyncLoopback(), try device(engine), try device(engine))
        let note = SyncNote(id: UUID(), title: "Hello", tags: ["a"])
        try await phone.save(note)

        try await server.sync(phone)
        let report = try await server.pull(into: laptop)

        #expect(report.applied == 1)
        #expect(try await laptop.fetch(SyncNote.self, id: note.id) == note)
        #expect(try await phone.sync.pendingChanges().isEmpty)
        #expect(try await laptop.sync.pendingChanges().isEmpty)  // remote writes aren't echoed back
    }

    @Test("offline edits to different records converge", arguments: Engine.allCases)
    func offlineConverge(engine: Engine) async throws {
        let (server, phone, laptop) = (SyncLoopback(), try device(engine), try device(engine))
        let a = SyncNote(id: UUID(), title: "From phone")
        let b = SyncNote(id: UUID(), title: "From laptop")
        try await phone.save(a)
        try await laptop.save(b)

        try await server.sync(phone)
        try await server.sync(laptop)
        try await server.sync(phone)

        for storage in [phone, laptop] {
            #expect(Set(try await storage.fetch(SyncNote.self).map(\.title)) == ["From phone", "From laptop"])
        }
    }

    @Test("the same record edited on two devices: the later edit wins everywhere", arguments: Engine.allCases)
    func lastWriterWins(engine: Engine) async throws {
        let clock = TestDateClock()
        let (server, phone, laptop) = (
            SyncLoopback(), try device(engine, clock: clock), try device(engine, clock: clock)
        )
        var note = SyncNote(id: UUID(), title: "Original")
        try await phone.save(note)
        try await server.sync(phone)
        try await server.sync(laptop)

        note.title = "Phone edit"
        try await phone.save(note)
        clock.advance(by: 60)
        note.title = "Laptop edit (later)"
        try await laptop.save(note)

        try await server.sync(phone)  // accepted
        let rejected = try await server.push(from: laptop)
        #expect(rejected.rejected == 1)  // stale: the laptop must pull first
        let report = try await server.pull(into: laptop)
        #expect(report.conflicts == 1)
        try await server.push(from: laptop)  // the laptop's newer edit, rebased
        try await server.sync(phone)

        for storage in [phone, laptop] {
            #expect(try await storage.fetch(SyncNote.self, id: note.id)?.title == "Laptop edit (later)")
            #expect(try await storage.sync.pendingChanges().isEmpty)
        }
    }

    @Test("an older local edit loses to a newer remote one", arguments: Engine.allCases)
    func newerRemoteWins(engine: Engine) async throws {
        let clock = TestDateClock()
        let (server, phone, laptop) = (
            SyncLoopback(), try device(engine, clock: clock), try device(engine, clock: clock)
        )
        var note = SyncNote(id: UUID(), title: "Original")
        try await phone.save(note)
        try await server.sync(phone)
        try await server.sync(laptop)

        note.title = "Laptop edit (earlier)"
        try await laptop.save(note)
        clock.advance(by: 60)
        note.title = "Phone edit (later)"
        try await phone.save(note)
        try await server.sync(phone)

        try await server.sync(laptop)

        #expect(try await laptop.fetch(SyncNote.self, id: note.id)?.title == "Phone edit (later)")
        #expect(try await laptop.sync.pendingChanges().isEmpty)
    }

    @Test("a custom resolver merges concurrent edits on both devices", arguments: Engine.allCases)
    func customMerge(engine: Engine) async throws {
        let clock = TestDateClock()
        let (server, phone, laptop) = (
            SyncLoopback(), try device(engine, clock: clock), try device(engine, clock: clock)
        )
        var note = MergingNote(id: UUID(), title: "List", tags: ["base"])
        try await phone.save(note)
        try await server.sync(phone)
        try await server.sync(laptop)

        note.tags = ["base", "phone"]
        try await phone.save(note)
        clock.advance(by: 10)
        var laptopNote = note
        laptopNote.title = "List (renamed)"
        laptopNote.tags = ["base", "laptop"]
        try await laptop.save(laptopNote)

        try await server.sync(phone)
        try await server.sync(laptop)  // conflict: merged, then pushed
        try await server.sync(phone)

        let expected = MergingNote(id: note.id, title: "List (renamed)", tags: ["base", "laptop", "phone"])
        #expect(try await phone.fetch(MergingNote.self, id: note.id) == expected)
        #expect(try await laptop.fetch(MergingNote.self, id: note.id) == expected)
    }

    @Test("deletes propagate, and an edit beats a concurrent delete by default", arguments: Engine.allCases)
    func deletes(engine: Engine) async throws {
        let (server, phone, laptop) = (SyncLoopback(), try device(engine), try device(engine))
        let kept = SyncNote(id: UUID(), title: "Kept")
        var edited = SyncNote(id: UUID(), title: "Edited")
        try await phone.save([kept, edited])
        try await server.sync(phone)
        try await server.sync(laptop)

        // Plain delete propagates.
        try await phone.delete(SyncNote.self, id: kept.id)
        try await server.sync(phone)
        try await server.sync(laptop)
        #expect(try await laptop.fetch(SyncNote.self, id: kept.id) == nil)
        #expect(try await phone.sync.pendingChanges().isEmpty)

        // Phone deletes while the laptop edits: the edit wins, and the record comes back.
        try await phone.delete(SyncNote.self, id: edited.id)
        edited.title = "Edited on laptop"
        try await laptop.save(edited)
        try await server.sync(phone)
        try await server.sync(laptop)
        try await server.sync(phone)

        #expect(try await phone.fetch(SyncNote.self, id: edited.id)?.title == "Edited on laptop")
        #expect(try await laptop.fetch(SyncNote.self, id: edited.id)?.title == "Edited on laptop")
    }

    @Test("a resolver can make a delete win over an edit", arguments: Engine.allCases)
    func deleteWins(engine: Engine) async throws {
        let (server, phone, laptop) = (SyncLoopback(), try device(engine), try device(engine))
        var note = DeletableNote(id: UUID(), title: "Doomed")
        try await phone.save(note)
        try await server.sync(phone)
        try await server.sync(laptop)

        try await phone.delete(DeletableNote.self, id: note.id)
        note.title = "Edited"
        try await laptop.save(note)
        try await server.sync(phone)
        try await server.sync(laptop)  // conflict: delete wins, tombstone pushed
        try await server.sync(phone)

        #expect(try await phone.fetch(DeletableNote.self, id: note.id) == nil)
        #expect(try await laptop.fetch(DeletableNote.self, id: note.id) == nil)
        #expect(await server.hasRecord(StorageKey.entity(typeName: "DeletableNote", id: note.id.uuidString)) == false)
    }

    @Test("removeAll on one device deletes nothing elsewhere", arguments: Engine.allCases)
    func localResetStaysLocal(engine: Engine) async throws {
        let (server, phone, laptop) = (SyncLoopback(), try device(engine), try device(engine))
        let note = SyncNote(id: UUID(), title: "Shared")
        try await phone.save(note)
        try await server.sync(phone)
        try await server.sync(laptop)

        try await phone.removeAll()
        try await server.sync(phone)  // a fresh device: pulls everything again, pushes nothing
        try await server.sync(laptop)

        #expect(try await laptop.fetch(SyncNote.self, id: note.id) == note)
        #expect(try await phone.fetch(SyncNote.self, id: note.id) == note)
    }

    @Test("a payload from a newer app version is kept, not dropped", arguments: Engine.allCases)
    func newerVersionPreserved(engine: Engine) async throws {
        let (server, laptop) = (SyncLoopback(), try device(engine))
        let id = UUID()
        let key = StorageKey.entity(typeName: "SyncNote", id: id.uuidString)
        await server.inject(key: key, payload: Data(#"{"future":true}"#.utf8), schemaVersion: 9, modifiedAt: Date())

        let report = try await server.pull(into: laptop)

        #expect(report.undecodable == 1)
        #expect(try await laptop.metadata(SyncNote.self, id: id)?.version == 9)
        await #expect {
            _ = try await laptop.fetch(SyncNote.self, id: id)
        } throws: { ($0 as? LocalStorageError)?.code == .migrationFailed }
    }

    @Test("changes for unregistered types are skipped", arguments: Engine.allCases)
    func unregisteredSkipped(engine: Engine) async throws {
        let storage = try device(engine)
        let report = try await storage.sync.apply([
            RemoteSyncChange(
                key: StorageKey.entity(typeName: "Unknown", id: "1"),
                operation: .upsert(payload: Data("{}".utf8), schemaVersion: 1, modifiedAt: Date()), remoteTag: nil)
        ])
        #expect(
            report
                == {
                    var r = SyncApplyReport()
                    r.skipped = 1
                    return r
                }())
    }

    @Test("live queries update when remote changes are applied", arguments: Engine.allCases)
    func liveQueryAfterApply(engine: Engine) async throws {
        let (server, phone, laptop) = (SyncLoopback(), try device(engine), try device(engine))
        var results = laptop.updates(of: SyncNote.self).makeAsyncIterator()
        #expect(try await results.next() == [])

        let note = SyncNote(id: UUID(), title: "Arrives")
        try await phone.save(note)
        try await server.sync(phone)
        try await server.pull(into: laptop)

        #expect(try await results.next() == [note])
    }

    @Test(
        "a local delete meeting a remote edit becomes a tombstone when the resolver deletes", arguments: Engine.allCases
    )
    func localDeleteVersusRemoteEdit(engine: Engine) async throws {
        let (server, phone, laptop) = (SyncLoopback(), try device(engine), try device(engine))
        var note = DeletableNote(id: UUID(), title: "Doomed")
        try await phone.save(note)
        try await server.sync(phone)
        try await server.sync(laptop)

        note.title = "Edited on laptop"
        try await laptop.save(note)
        try await server.sync(laptop)  // the edit reaches the server first
        try await phone.delete(DeletableNote.self, id: note.id)
        try await server.sync(phone)  // conflict on the phone: tombstone kept and pushed
        try await server.sync(laptop)

        #expect(try await phone.fetch(DeletableNote.self, id: note.id) == nil)
        #expect(try await laptop.fetch(DeletableNote.self, id: note.id) == nil)
    }

    @Test("a conflict with a payload from a newer app version keeps the remote version", arguments: Engine.allCases)
    func conflictWithNewerVersion(engine: Engine) async throws {
        let (server, laptop) = (SyncLoopback(), try device(engine))
        var note = SyncNote(id: UUID(), title: "Mine")
        try await laptop.save(note)
        try await server.sync(laptop)
        note.title = "Local edit"
        try await laptop.save(note)

        await server.inject(key: key(note), payload: Data(#"{"v9":1}"#.utf8), schemaVersion: 9, modifiedAt: Date())
        let report = try await server.pull(into: laptop)

        #expect(report.conflicts == 1)
        #expect(report.undecodable == 1)
        #expect(try await laptop.metadata(SyncNote.self, id: note.id)?.version == 9)
        #expect(try await laptop.sync.pendingChanges().isEmpty)
    }

    @Test("deleteAll of a synced type leaves tombstones for synced records", arguments: Engine.allCases)
    func deleteAllTombstones(engine: Engine) async throws {
        let (server, phone, laptop) = (SyncLoopback(), try device(engine), try device(engine))
        try await phone.save((0..<3).map { SyncNote(id: UUID(), title: "N\($0)") })
        try await server.sync(phone)
        try await server.sync(laptop)

        try await phone.deleteAll(SyncNote.self)
        #expect(try await phone.sync.pendingChanges().filter { $0.operation == .delete }.count == 3)
        try await server.sync(phone)
        try await server.sync(laptop)

        #expect(try await laptop.count(SyncNote.self) == 0)
    }

    @Test("journal revisions keep rising after the store is reopened")
    func revisionsSurviveReopen() async throws {
        let name = "SwiftLocalStorageTests-SyncReopen-\(UUID().uuidString)"
        var configuration = LocalStorageConfiguration(name: name)
        configuration.syncedTypes = [SyncNote.self]
        defer {
            let url = ModelConfiguration(name).url
            for suffix in ["", "-shm", "-wal"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        }
        let first = SyncNote(id: UUID(), title: "Before")
        let before = try await {
            let storage = try LocalStorage(configuration: configuration)
            try await storage.save(first)
            return try #require(try await storage.sync.pendingChanges().first?.revision)
        }()

        let reopened = try LocalStorage(configuration: configuration)
        try await reopened.save(SyncNote(id: UUID(), title: "After"))
        let revisions = try await reopened.sync.pendingChanges().map(\.revision)

        #expect(revisions.count == 2)
        #expect(revisions.max()! > before)
    }

    @Test("an engine without a journal fails sync calls with persistenceFailed")
    func unsupportedEngine() async throws {
        var configuration = LocalStorageConfiguration.inMemory
        configuration.syncedTypes = [SyncNote.self]
        let storage = LocalStorage(configuration: configuration, engine: ErrorTests.FailingEngine(), now: { Date() })
        let calls: [@Sendable () async throws -> Void] = [
            { _ = try await storage.sync.pendingChanges() },
            { try await storage.sync.acknowledge([SyncAcknowledgement(key: "k", revision: 1, remoteTag: nil)]) },
            {
                _ = try await storage.sync.apply([
                    RemoteSyncChange(key: "e|SyncNote|1", operation: .delete(deletedAt: Date()), remoteTag: nil)
                ])
            },
            { _ = try await storage.sync.enqueueExisting(SyncNote.self) },
            { _ = try await storage.sync.state(named: "s") },
            { try await storage.sync.setState(nil, named: "s") },
        ]
        for call in calls {
            await #expect {
                try await call()
            } throws: { ($0 as? LocalStorageError)?.code == .persistenceFailed }
        }
    }

    @Test("a resolver can delete a record that both devices edited", arguments: Engine.allCases)
    func resolverDeletesEditedRecord(engine: Engine) async throws {
        let (server, phone, laptop) = (SyncLoopback(), try device(engine), try device(engine))
        var note = ArchivableNote(id: UUID(), title: "Draft")
        try await phone.save(note)
        try await server.sync(phone)
        try await server.sync(laptop)

        note.title = "archive"
        try await phone.save(note)
        try await server.sync(phone)
        note.title = "Still editing"
        try await laptop.save(note)
        try await server.sync(laptop)  // conflict: the resolver deletes, and the tombstone is pushed
        try await server.sync(phone)

        #expect(try await laptop.fetch(ArchivableNote.self, id: note.id) == nil)
        #expect(try await phone.fetch(ArchivableNote.self, id: note.id) == nil)
        #expect(try await laptop.sync.pendingChanges().isEmpty)
    }

    // MARK: - Adapter support

    @Test("the journal stream fires for synced writes only", arguments: Engine.allCases)
    func journalChangesStream(engine: Engine) async throws {
        let storage = try device(engine)
        var signals = storage.sync.journalChanges().makeAsyncIterator()

        try await storage.save(User.make())  // unsynced
        try await storage.save(SyncNote(id: UUID(), title: "Cached"), expiration: .hours(1))  // expiring
        let note = SyncNote(id: UUID(), title: "Synced")
        try await storage.save(note)
        #expect(await signals.next() != nil)  // the first signal comes from the synced save

        try await storage.sync.acknowledge(
            try await storage.sync.pendingChanges().map {
                SyncAcknowledgement(key: $0.key, revision: $0.revision, remoteTag: Data("1".utf8))
            })
        try await storage.delete(SyncNote.self, id: note.id)
        #expect(await signals.next() != nil)  // the tombstone
        #expect(try await storage.sync.pendingChanges().map(\.operation) == [.delete])
    }

    @Test("resetSyncState clears journal and state but keeps records", arguments: Engine.allCases)
    func resetSyncState(engine: Engine) async throws {
        let (server, phone) = (SyncLoopback(), try device(engine))
        let note = SyncNote(id: UUID(), title: "Kept")
        try await phone.save(note)
        try await server.sync(phone)
        try await phone.sync.setState(Data("cursor".utf8), named: "cloudkit")
        try await phone.save(SyncNote(id: UUID(), title: "Pending"))

        try await phone.sync.resetSyncState()

        #expect(try await phone.sync.pendingChanges().isEmpty)
        #expect(try await phone.sync.state(named: "cloudkit") == nil)
        #expect(try await phone.count(SyncNote.self) == 2)
        // A new account starts clean: every local record is queued again.
        #expect(try await phone.sync.enqueueAllExisting() == 2)
        #expect(try await phone.sync.enqueueExisting(SyncNote.self) == 0)
    }
}
