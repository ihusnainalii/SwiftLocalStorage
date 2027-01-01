import Foundation

// MARK: - Observation

extension LocalStorage {
    /// Every change to stored values of `type` made through this storage, as it happens.
    ///
    /// ```swift
    /// for await change in storage.changes(of: User.self) { ... }
    /// ```
    ///
    /// Events arrive after each write commits. The stream buffers every event and ends when the
    /// consuming task is cancelled.
    public func changes<T: Identifiable & Codable & Sendable>(of type: T.Type) -> AsyncStream<StorageChange<T>> {
        let typeName = StorageKey.typeName(of: type)
        let hub = hub
        return AsyncStream { continuation in
            let token = hub.subscribe(typeName: typeName) { raw in
                if let change = StorageChange<T>(raw) { continuation.yield(change) }
            }
            continuation.onTermination = { _ in hub.unsubscribe(typeName: typeName, token: token) }
        }
    }

    /// The current values of `type` (sorted and sliced by `options`), then the values again after
    /// every change to the type. A live query for SwiftUI:
    ///
    /// ```swift
    /// .task {
    ///     for try await users in storage.updates(of: User.self) { self.users = users }
    /// }
    /// ```
    ///
    /// Bursts of writes are coalesced into one refetch. If the consumer falls behind, it receives
    /// the newest result.
    public func updates<T: Identifiable & Codable & Sendable>(
        of type: T.Type, options: FetchOptions = .default
    ) -> AsyncThrowingStream<[T], any Error> {
        live(StorageKey.typeName(of: type)) { try await self.fetch(type, options: options) }
    }

    /// The values of `type` matching every condition in `filters`, ordered and sliced like
    /// ``fetch(_:matching:orderedBy:options:)``, then again after every change to the type. A live
    /// query that filters, orders and slices in the store:
    ///
    /// ```swift
    /// for try await admins in storage.updates(of: User.self, matching: [.equals("role", "admin")]) { … }
    /// ```
    ///
    /// Bursts of writes are coalesced into one refetch, as for ``updates(of:options:)``.
    public func updates<T: Identifiable & Codable & Sendable & LocalStorageIndexed>(
        of type: T.Type, matching filters: [StorageFilter], orderedBy order: StorageIndexOrder? = nil,
        options: FetchOptions = .default
    ) -> AsyncThrowingStream<[T], any Error> {
        live(StorageKey.typeName(of: type)) {
            try await self.fetch(type, matching: filters, orderedBy: order, options: options)
        }
    }

    /// The value stored under `key`, then the value again after every change to it. `nil` means
    /// nothing is stored.
    ///
    /// ```swift
    /// for try await settings in storage.updates(of: AppSettings.self, forKey: "settings") { … }
    /// ```
    ///
    /// Follows `set(_:forKey:)` and `remove(forKey:)` made through this storage, coalesced as for
    /// ``updates(of:options:)``. An entry that expires shows as `nil` at the next change or
    /// ``removeExpired()``, not at the moment it expires.
    public func updates<V: Codable & Sendable>(
        of type: V.Type, forKey key: String
    ) -> AsyncThrowingStream<V?, any Error> {
        live(StorageKey.keyValue(key)) { try await self.get(type, forKey: key) }
    }

    /// Emits `fetch()` now, then once per burst of changes published to `channel`.
    func live<Result: Sendable>(
        _ channel: String, fetch: @escaping @Sendable () async throws -> Result
    ) -> AsyncThrowingStream<Result, any Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            // Subscribe before the first fetch so no change can slip between the two.
            let changes = self.signals(channel)
            let task = Task {
                do {
                    continuation.yield(try await fetch())
                    for await _ in changes {
                        continuation.yield(try await fetch())
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Fires after changes published to `channel`; a burst fires once.
    private func signals(_ channel: String) -> AsyncStream<Void> {
        let hub = hub
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let token = hub.subscribe(typeName: channel) { _ in continuation.yield() }
            continuation.onTermination = { _ in hub.unsubscribe(typeName: channel, token: token) }
        }
    }

    /// Every stored value of `type`, oldest first, loaded `batchSize` at a time as the loop
    /// advances, so large types are never fully in memory.
    public func all<T: Identifiable & Codable & Sendable>(_ type: T.Type, batchSize: Int = 100) -> StorageSequence<T> {
        precondition(batchSize >= 1, "batchSize must be at least 1")
        return StorageSequence(storage: self, batchSize: batchSize)
    }
}
