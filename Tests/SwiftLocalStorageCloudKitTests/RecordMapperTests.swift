import CloudKit
import Foundation
import Testing
@_spi(SwiftLocalStorageTesting) @_spi(SwiftLocalStorageSync) import SwiftLocalStorage
@_spi(SwiftLocalStorageSync) @testable import SwiftLocalStorageCloudKit

/// A synced type for adapter tests.
struct CloudNote: Codable, Identifiable, Sendable, Equatable, LocalStorageSyncable {
    static var storageTypeName: String { "CloudNote" }
    let id: String
    var title: String
    var body = ""
}

/// An in-memory store that syncs `CloudNote`.
func cloudDevice() -> LocalStorage {
    var configuration = LocalStorageConfiguration.inMemory
    configuration.syncedTypes = [CloudNote.self]
    return LocalStorage(configuration: configuration, engine: InMemoryStorageEngine())
}

@Suite("CloudKit record mapping")
struct RecordMapperTests {

    let mapper = CloudKitRecordMapper()

    private func pending(_ note: CloudNote) async throws -> PendingSyncChange {
        let storage = cloudDevice()
        try await storage.save(note)
        return try #require(try await storage.sync.pendingChanges().first)
    }

    @Test("a small payload round-trips through a record")
    func smallPayload() async throws {
        let note = CloudNote(id: "1", title: "Hello")
        let change = try await pending(note)
        let record = try #require(try mapper.record(for: change))

        #expect(record.recordType == "SLSRecord")
        #expect(record.recordID.recordName == "e|CloudNote|1")
        #expect(record.recordID.zoneID.zoneName == "SwiftLocalStorage")
        #expect(record["payloadAsset"] == nil)

        let remote = try mapper.remoteChange(from: record)
        #expect(remote.key == change.key)
        guard case .upsert(let payload, let version, _) = remote.operation else {
            Issue.record("expected an upsert")
            return
        }
        #expect(version == 1)
        #expect(try JSONDecoder().decode(CloudNote.self, from: payload) == note)
        #expect(remote.remoteTag != nil)
    }

    @Test("a large payload travels as an asset")
    func largePayload() async throws {
        let note = CloudNote(id: "2", title: "Big", body: String(repeating: "x", count: 800_000))
        let record = try #require(try mapper.record(for: try await pending(note)))

        #expect(record["payload"] == nil)
        #expect(record["payloadAsset"] is CKAsset)
        guard case .upsert(let payload, _, _) = try mapper.remoteChange(from: record).operation else {
            Issue.record("expected an upsert")
            return
        }
        #expect(try JSONDecoder().decode(CloudNote.self, from: payload) == note)
    }

    @Test("a key too long for a record name is hashed and kept in a field")
    func longKey() async throws {
        let note = CloudNote(id: String(repeating: "k", count: 300), title: "Long")
        let change = try await pending(note)
        let record = try #require(try mapper.record(for: change))

        #expect(CloudKitRecordMapper.isHashed(record.recordID.recordName))
        #expect(record.recordID.recordName.utf8.count <= 255)
        #expect(record["key"] as? String == change.key)
        #expect(try mapper.remoteChange(from: record).key == change.key)
        #expect(!CloudKitRecordMapper.isHashed(mapper.recordID(forKey: "e|CloudNote|short").recordName))
    }

    @Test("records rebuilt from system fields keep their identity")
    func systemFieldsRoundTrip() throws {
        let original = CKRecord(recordType: "SLSRecord", recordID: mapper.recordID(forKey: "e|CloudNote|9"))
        let rebuilt = try #require(
            CloudKitRecordMapper.record(fromSystemFields: CloudKitRecordMapper.systemFields(of: original)))

        #expect(rebuilt.recordID == original.recordID)
        #expect(rebuilt.recordType == "SLSRecord")
        #expect(CloudKitRecordMapper.record(fromSystemFields: Data("junk".utf8)) == nil)
    }

    @Test("a record without its key or payload is rejected")
    func missingFields() {
        let record = CKRecord(recordType: "SLSRecord", recordID: mapper.recordID(forKey: "e|CloudNote|x"))
        #expect(throws: CloudKitRecordMapper.MissingField(name: "key")) { try mapper.remoteChange(from: record) }
        record["key"] = "e|CloudNote|x"
        #expect(throws: CloudKitRecordMapper.MissingField(name: "payload")) { try mapper.remoteChange(from: record) }
    }
}
