#if canImport(SwiftUI)
import Foundation
import SwiftUI
import Testing
@_spi(SwiftLocalStorageTesting) @testable import SwiftLocalStorage

@MainActor @Suite("StoredQuery")
struct StoredQueryTests {

    private typealias Loader = StoredQueryLoader<User>
    private struct Failure: Error {}

    /// Waits for `condition`; the main actor stays free for the loader's task.
    private func eventually(
        _ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("Timed out", sourceLocation: sourceLocation)
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func all(_ options: FetchOptions = .default) -> Loader.Open {
        { $0.updates(of: User.self, options: options) }
    }

    @Test("loads, then follows writes")
    func follows() async throws {
        let storage = try makeStorage()
        let loader = Loader()
        #expect(loader.isLoading)

        loader.follow(.init(), in: storage, open: all())
        try await eventually { !loader.isLoading }
        #expect(loader.values.isEmpty)

        let user = User.make()
        try await storage.save(user)
        try await eventually { loader.values == [user] }
    }

    @Test("a new query or storage replaces the old one; the same query doesn't restart")
    func replaces() async throws {
        let (first, second) = (try makeStorage(), try makeStorage())
        let (a, b) = (User.make("A"), User.make("B"))
        try await first.save([a, b])
        let loader = Loader()

        loader.follow(.init(), in: first, open: all())
        try await eventually { loader.values == [a, b] }

        loader.follow(.init(), in: first) { _ in
            Issue.record("restarted an unchanged query")
            return AsyncThrowingStream { $0.finish() }
        }

        let limited = FetchOptions(sort: .newestFirst, limit: 1)
        loader.follow(.init(options: limited), in: first, open: all(limited))
        #expect(loader.values == [a, b], "old values stay until the new result")
        try await eventually { loader.values == [b] }

        loader.follow(.init(options: limited), in: second, open: all(limited))
        try await eventually { loader.values.isEmpty }
    }

    @Test("a replaced query can't deliver a late result")
    func dropsLateResults() async throws {
        let storage = try makeStorage()
        let loader = Loader()
        let (late, continuation) = AsyncThrowingStream.makeStream(of: [User].self, throwing: (any Error).self)
        loader.follow(.init(), in: storage) { _ in late }

        loader.follow(.init(options: .init(limit: 1)), in: storage, open: all())
        continuation.yield([User.make("Late")])
        try await eventually { !loader.isLoading }
        try await Task.sleep(for: .milliseconds(50))
        #expect(loader.values.isEmpty)
    }

    @Test("an error keeps the last values, and a new query recovers")
    func errors() async throws {
        let storage = try makeStorage()
        let loader = Loader()
        let user = User.make()
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: [User].self, throwing: (any Error).self)
        loader.follow(.init(), in: storage) { _ in stream }
        continuation.yield([user])
        try await eventually { loader.values == [user] }

        continuation.finish(throwing: Failure())
        try await eventually { loader.error is Failure }
        #expect(loader.values == [user])

        loader.follow(.init(options: .init(limit: 5)), in: storage, open: all())
        try await eventually { loader.error == nil }
        #expect(loader.values.isEmpty)
    }

    @Test("releasing the loader ends its stream")
    func cancels() async throws {
        let storage = try makeStorage()
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: [User].self, throwing: (any Error).self)
        let ended = Flag()
        continuation.onTermination = { _ in ended.set() }
        var loader: Loader? = Loader()
        loader?.follow(.init(), in: storage) { _ in stream }
        let released = { [weak loader] in loader }
        loader = nil
        #expect(released() == nil)
        try await eventually { ended.isSet }
    }

    #if os(macOS)
    private struct Probe: View {
        @StoredQuery(Label.self, matching: [.equals("name", "keep")]) private var labels
        let seen: @MainActor ([Label], Bool) -> Void

        var body: some View {
            seen(labels, $labels.isLoading)
            return Text("\(labels.count)")
        }
    }

    @Test("a hosted view renders the environment's storage and updates")
    func hosted() async throws {
        let storage = try makeStorage()
        var (labels, isLoading) = ([Label](), true)
        let host = NSHostingView(
            rootView: Probe { (labels, isLoading) = ($0, $1) }.localStorage(storage))
        host.frame = .init(x: 0, y: 0, width: 100, height: 100)
        func rendered(_ condition: () -> Bool) -> Bool {
            host.layoutSubtreeIfNeeded()
            return condition()
        }

        try await eventually { rendered { !isLoading } }
        #expect(labels.isEmpty)
        try await storage.save([Label(id: 1, name: "keep", rank: 1), Label(id: 2, name: "drop", rank: 2)])
        try await eventually { rendered { labels.map(\.id) == [1] } }
    }
    #endif
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
#endif
