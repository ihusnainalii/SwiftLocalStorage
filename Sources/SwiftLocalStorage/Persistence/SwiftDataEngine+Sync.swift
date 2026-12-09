import Foundation
import SwiftData

// The sync journal, metadata and adapter state. Journal rows are written in the same
// `ModelContext.save()` as the records they describe (see `transaction`).
extension SwiftDataEngine {

    static let revisionStateName = "_journal.revision"

    func delete(keys: [String], journal: Bool) async throws {
        guard journal else { return try await delete(keys: keys) }
        try transaction {
            let existing = try models(forKeys: keys)
            var entries = try journalModels(forKeys: Array(existing.keys))
            for (key, model) in existing {
                let typeName = model.typeName
                modelContext.delete(model)
                try recordChange(key: key, typeName: typeName, isDeletion: true, entries: &entries)
            }
        }
    }

    func deleteAll(kind: RecordKind, typeName: String, journal: Bool) async throws {
        guard journal else { return try await deleteAll(kind: kind, typeName: typeName) }
        let kindRaw = kind.rawValue
        let keys = try modelContext.fetch(
            FetchDescriptor<StoredRecord>(predicate: #Predicate { $0.kind == kindRaw && $0.typeName == typeName })
        ).map(\.key)
        try await delete(keys: keys, journal: true)
    }

    func journal(limit: Int) async throws -> [JournalSnapshot] {
        var descriptor = FetchDescriptor<SyncJournalEntry>(sortBy: [SortDescriptor(\.revision)])
        descriptor.fetchLimit = max(limit, 1)
        return try modelContext.fetch(descriptor).map(Self.snapshot)
    }

    func journalEntries(forKeys keys: [String]) async throws -> [String: JournalSnapshot] {
        try journalModels(forKeys: keys).mapValues(Self.snapshot)
    }

    func syncMetadata(forKeys keys: [String]) async throws -> [String: SyncMetadataSnapshot] {
        try metadataModels(forKeys: keys).mapValues(Self.snapshot)
    }

    func journalUnsynced(typeName: String) async throws -> Int {
        let entity = RecordKind.entity.rawValue
        let candidates = try modelContext.fetch(
            FetchDescriptor<StoredRecord>(
                predicate: #Predicate { $0.kind == entity && $0.typeName == typeName && $0.expiresAt == nil },
                sortBy: [SortDescriptor(\.sequence)]))
        let keys = candidates.map(\.key)
        let synced = try metadataModels(forKeys: keys)
        var entries = try journalModels(forKeys: keys)
        let unsynced = keys.filter { synced[$0] == nil && entries[$0] == nil }
        try transaction {
            for key in unsynced {
                try recordChange(key: key, typeName: typeName, isDeletion: false, entries: &entries)
            }
        }
        return unsynced.count
    }

    func acknowledge(_ acks: [SyncAcknowledgement]) async throws {
        let keys = acks.map(\.key)
        try transaction {
            let entries = try journalModels(forKeys: keys)
            let records = try models(forKeys: keys)
            var metadata = try metadataModels(forKeys: keys)
            for ack in acks {
                guard let entry = entries[ack.key], entry.revision == ack.revision else { continue }
                if entry.isDeletion {
                    if let row = metadata.removeValue(forKey: ack.key) { modelContext.delete(row) }
                } else if let record = records[ack.key] {
                    let row = metadataRow(ack.key, in: &metadata)
                    row.remoteTag = ack.remoteTag
                    row.basePayload = record.payload
                    row.baseVersion = record.schemaVersion
                    row.remoteModifiedAt = record.updatedAt
                }
                modelContext.delete(entry)
            }
        }
    }

    func applyRemote(_ batch: RemoteApplyBatch, now: Date) async throws -> Set<String> {
        try transaction {
            let current = try journalModels(forKeys: Array(batch.expectedRevisions.keys))
            let skipped = Set(batch.expectedRevisions.filter { (current[$0.key]?.revision ?? 0) != $0.value }.keys)
            let touched = Set(batch.metadata.map(\.key) + batch.removedMetadata).subtracting(skipped)
            var metadata = try metadataModels(forKeys: Array(touched))
            for snapshot in batch.metadata where !skipped.contains(snapshot.key) {
                let row = metadataRow(snapshot.key, in: &metadata)
                row.remoteTag = snapshot.remoteTag
                row.basePayload = snapshot.basePayload
                row.baseVersion = snapshot.baseVersion
                row.remoteModifiedAt = snapshot.remoteModifiedAt
            }
            for key in batch.removedMetadata where !skipped.contains(key) {
                if let row = metadata.removeValue(forKey: key) { modelContext.delete(row) }
            }
            var entries = try journalModels(forKeys: batch.clearedJournal + batch.deletions.map(\.key))
            for key in batch.clearedJournal where !skipped.contains(key) {
                if let entry = entries.removeValue(forKey: key) { modelContext.delete(entry) }
            }
            _ = try writeRecords(batch.writes.filter { !skipped.contains($0.key) }, now: now)
            let deletions = batch.deletions.filter { !skipped.contains($0.key) }
            let doomed = try models(forKeys: deletions.map(\.key))
            for deletion in deletions {
                if let model = doomed[deletion.key] { modelContext.delete(model) }
                if deletion.journal {
                    try recordChange(
                        key: deletion.key, typeName: deletion.typeName, isDeletion: true, entries: &entries)
                }
            }
            return skipped
        }
    }

    func resetSync() async throws {
        try transaction {
            try modelContext.delete(model: SyncJournalEntry.self)
            try modelContext.delete(model: SyncRecordMetadata.self)
            try modelContext.delete(model: SyncStateEntry.self)
        }
        lastRevision = nil
    }

    func syncState(named name: String) async throws -> Data? {
        try stateRow(named: name)?.data
    }

    func setSyncState(_ data: Data?, named name: String) async throws {
        try transaction {
            let existing = try stateRow(named: name)
            switch (existing, data) {
            case (let row?, let data?): row.data = data
            case (let row?, nil): modelContext.delete(row)
            case (nil, let data?): modelContext.insert(SyncStateEntry(name: name, data: data))
            case (nil, nil): break
            }
        }
    }

    /// Records a local change in the journal (no save). A deletion of a record that was never
    /// synced just drops its entry: there is nothing to delete remotely.
    func recordChange(
        key: String, typeName: String, isDeletion: Bool, entries: inout [String: SyncJournalEntry]
    ) throws {
        if isDeletion, try metadataModels(forKeys: [key]).isEmpty {
            if let entry = entries.removeValue(forKey: key) { modelContext.delete(entry) }
            return
        }
        let revision = try nextRevision()
        if let entry = entries[key] {
            entry.isDeletion = isDeletion
            entry.revision = revision
            entry.typeName = typeName
        } else {
            let entry = SyncJournalEntry(key: key, typeName: typeName, isDeletion: isDeletion, revision: revision)
            modelContext.insert(entry)
            entries[key] = entry
        }
    }

    func nextRevision() throws -> Int {
        if lastRevision == nil {
            let stored = try stateRow(named: Self.revisionStateName)?.data
            lastRevision = stored.flatMap { String(bytes: $0, encoding: .utf8) }.flatMap { Int($0) } ?? 0
        }
        lastRevision! += 1
        return lastRevision!
    }

    /// Writes the revision counter into the pending transaction if it moved.
    func persistRevision() throws {
        guard let lastRevision else { return }
        let data = Data(String(lastRevision).utf8)
        if let row = try stateRow(named: Self.revisionStateName) {
            if row.data != data { row.data = data }
        } else if lastRevision > 0 {
            modelContext.insert(SyncStateEntry(name: Self.revisionStateName, data: data))
        }
    }

    func journalModels(forKeys keys: [String]) throws -> [String: SyncJournalEntry] {
        var result: [String: SyncJournalEntry] = [:]
        for start in stride(from: 0, to: keys.count, by: 500) {
            let chunk = Array(keys[start..<min(start + 500, keys.count)])
            for entry in try modelContext.fetch(
                FetchDescriptor(predicate: #Predicate<SyncJournalEntry> { chunk.contains($0.key) }))
            {
                result[entry.key] = entry
            }
        }
        return result
    }

    func metadataModels(forKeys keys: [String]) throws -> [String: SyncRecordMetadata] {
        var result: [String: SyncRecordMetadata] = [:]
        for start in stride(from: 0, to: keys.count, by: 500) {
            let chunk = Array(keys[start..<min(start + 500, keys.count)])
            for row in try modelContext.fetch(
                FetchDescriptor(predicate: #Predicate<SyncRecordMetadata> { chunk.contains($0.key) }))
            {
                result[row.key] = row
            }
        }
        return result
    }

    func metadataRow(_ key: String, in rows: inout [String: SyncRecordMetadata]) -> SyncRecordMetadata {
        if let row = rows[key] { return row }
        let row = SyncRecordMetadata(key: key)
        modelContext.insert(row)
        rows[key] = row
        return row
    }

    func stateRow(named name: String) throws -> SyncStateEntry? {
        var descriptor = FetchDescriptor<SyncStateEntry>(predicate: #Predicate { $0.name == name })
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }

    static func snapshot(_ entry: SyncJournalEntry) -> JournalSnapshot {
        JournalSnapshot(
            key: entry.key, typeName: entry.typeName, isDeletion: entry.isDeletion, revision: entry.revision)
    }

    static func snapshot(_ row: SyncRecordMetadata) -> SyncMetadataSnapshot {
        SyncMetadataSnapshot(
            key: row.key, remoteTag: row.remoteTag, basePayload: row.basePayload,
            baseVersion: row.baseVersion, remoteModifiedAt: row.remoteModifiedAt)
    }
}
