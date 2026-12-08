import Foundation

/// An in-process stand-in for a sync backend, for testing sync without a network. **Preview** API.
///
/// It keeps the latest version of every record with a change tag, and a change feed each device
/// reads from its own cursor. Like CloudKit, it rejects a push based on a stale version: the
/// device must pull (and resolve) first, then push again.
///
/// ```swift
/// let server = SyncLoopback()
/// try await server.sync(phone)    // pull, then push
/// try await server.sync(laptop)
/// ```
@_spi(SwiftLocalStorageTesting) @_spi(SwiftLocalStorageSync)
public actor SyncLoopback {
    private struct Row {
        var payload: Data?
        var schemaVersion: Int
        var modifiedAt: Date
        var tag: Int
    }

    private var rows: [String: Row] = [:]
    private var lastTag = 0
    private let cursorName: String

    /// - Parameter cursorName: the adapter state name each device's cursor is saved under.
    public init(cursorName: String = "loopback") {
        self.cursorName = cursorName
    }

    /// Pushes the device's pending changes. Returns how many were accepted and how many were
    /// rejected because the server holds a newer version.
    @discardableResult
    public func push(from storage: LocalStorage) async throws -> (accepted: Int, rejected: Int) {
        var acknowledgements: [SyncAcknowledgement] = []
        var rejected = 0
        for change in try await storage.sync.pendingChanges(limit: .max) {
            let base = change.remoteTag.map(Self.tag(from:))
            if let current = rows[change.key], current.tag != base {
                rejected += 1
                continue
            }
            lastTag += 1
            switch change.operation {
            case .upsert(let payload, let schemaVersion, let modifiedAt):
                rows[change.key] = Row(
                    payload: payload, schemaVersion: schemaVersion, modifiedAt: modifiedAt, tag: lastTag)
            case .delete:
                rows[change.key] = Row(payload: nil, schemaVersion: 0, modifiedAt: storage.now(), tag: lastTag)
            }
            acknowledgements.append(
                SyncAcknowledgement(key: change.key, revision: change.revision, remoteTag: Self.data(from: lastTag)))
        }
        try await storage.sync.acknowledge(acknowledgements)
        return (acknowledgements.count, rejected)
    }

    /// Applies every change since the device's cursor, then advances the cursor.
    @discardableResult
    public func pull(into storage: LocalStorage) async throws -> SyncApplyReport {
        let cursor = try await storage.sync.state(named: cursorName).map(Self.tag(from:)) ?? 0
        let changes = rows.filter { $0.value.tag > cursor }.sorted { $0.value.tag < $1.value.tag }.map { key, row in
            RemoteSyncChange(
                key: key,
                operation: row.payload.map {
                    .upsert(payload: $0, schemaVersion: row.schemaVersion, modifiedAt: row.modifiedAt)
                } ?? .delete(deletedAt: row.modifiedAt),
                remoteTag: Self.data(from: row.tag))
        }
        let report = try await storage.sync.apply(changes)
        try await storage.sync.setState(Self.data(from: lastTag), named: cursorName)
        return report
    }

    /// Pull, then push: the usual adapter cycle.
    public func sync(_ storage: LocalStorage) async throws {
        try await pull(into: storage)
        try await push(from: storage)
    }

    /// Stores a raw remote version, as if another (perhaps newer) app had pushed it.
    public func inject(key: String, payload: Data, schemaVersion: Int, modifiedAt: Date) {
        lastTag += 1
        rows[key] = Row(payload: payload, schemaVersion: schemaVersion, modifiedAt: modifiedAt, tag: lastTag)
    }

    /// Whether the server holds a live (not deleted) version of `key`.
    public func hasRecord(_ key: String) -> Bool { rows[key]?.payload != nil }

    private static func data(from tag: Int) -> Data { Data(String(tag).utf8) }
    private static func tag(from data: Data) -> Int { String(bytes: data, encoding: .utf8).flatMap { Int($0) } ?? 0 }
}
