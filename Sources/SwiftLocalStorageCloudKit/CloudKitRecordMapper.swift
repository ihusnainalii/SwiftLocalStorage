import CloudKit
import CryptoKit
import Foundation
@_spi(SwiftLocalStorageSync) import SwiftLocalStorage

/// Converts between the core's sync values and CloudKit records.
///
/// Every synced type shares one record type, so a single schema needs deploying. The record name
/// is the record key; a key longer than CloudKit's 255-byte limit is hashed, and the key itself
/// always travels in the `key` field.
struct CloudKitRecordMapper: Sendable {
    static let recordType = "SLSRecord"
    static let zoneName = "SwiftLocalStorage"
    /// Payloads above this size go into a `CKAsset` (a record is capped at about 1 MB).
    static let assetThreshold = 700_000

    enum Field {
        static let key = "key"
        static let typeName = "typeName"
        static let schemaVersion = "schemaVersion"
        static let modifiedAt = "modifiedAt"
        static let payload = "payload"
        static let payloadAsset = "payloadAsset"
    }

    struct MissingField: Error, Equatable {
        let name: String
    }

    let zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
    /// Where large payloads are written before CloudKit uploads them.
    let assetDirectory: URL

    init(assetDirectory: URL = FileManager.default.temporaryDirectory) {
        self.assetDirectory = assetDirectory
    }

    var zone: CKRecordZone { CKRecordZone(zoneID: zoneID) }

    func recordID(forKey key: String) -> CKRecord.ID {
        CKRecord.ID(recordName: Self.recordName(forKey: key), zoneID: zoneID)
    }

    /// The key itself, or `h|` plus its SHA-256 when it is too long for a record name.
    static func recordName(forKey key: String) -> String {
        guard key.utf8.count > 255 else { return key }
        return "h|" + SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Whether a record name is a hash, so the key must be looked up (deletions carry no fields).
    static func isHashed(_ recordName: String) -> Bool { recordName.hasPrefix("h|") }

    /// The record to save for a pending upsert, rebuilt from its last system fields when it was
    /// synced before (so the save carries CloudKit's change tag). Returns `nil` for a deletion.
    func record(for change: PendingSyncChange) throws -> CKRecord? {
        guard case .upsert(let payload, let schemaVersion, let modifiedAt) = change.operation else { return nil }
        let record =
            change.remoteTag.flatMap(Self.record(fromSystemFields:))
            ?? CKRecord(recordType: Self.recordType, recordID: recordID(forKey: change.key))
        record[Field.key] = change.key
        record[Field.typeName] = change.typeName
        record[Field.schemaVersion] = Int64(schemaVersion)
        record[Field.modifiedAt] = modifiedAt
        if payload.count > Self.assetThreshold {
            let url = assetDirectory.appendingPathComponent("sls-\(UUID().uuidString)")
            try payload.write(to: url)
            record[Field.payloadAsset] = CKAsset(fileURL: url)
            record[Field.payload] = nil
        } else {
            record[Field.payload] = payload
            record[Field.payloadAsset] = nil
        }
        return record
    }

    /// A fetched or server record, as a remote upsert.
    func remoteChange(from record: CKRecord) throws -> RemoteSyncChange {
        guard let key = record[Field.key] as? String else { throw MissingField(name: Field.key) }
        let payload: Data
        if let data = record[Field.payload] as? Data {
            payload = data
        } else if let asset = record[Field.payloadAsset] as? CKAsset, let url = asset.fileURL {
            payload = try Data(contentsOf: url)
        } else {
            throw MissingField(name: Field.payload)
        }
        let schemaVersion = (record[Field.schemaVersion] as? Int64).map(Int.init) ?? 1
        let modifiedAt = record[Field.modifiedAt] as? Date ?? record.modificationDate ?? Date()
        return RemoteSyncChange(
            key: key, operation: .upsert(payload: payload, schemaVersion: schemaVersion, modifiedAt: modifiedAt),
            remoteTag: Self.systemFields(of: record))
    }

    /// The record's CloudKit metadata (ID, change tag), archived as the core's opaque remote tag.
    static func systemFields(of record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    /// A record carrying only the archived system fields, ready for new values.
    static func record(fromSystemFields data: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder)
    }
}
