import Foundation
import Testing
@_spi(SwiftLocalStorageTesting) @testable import SwiftLocalStorage

@Suite("Key-value observation")
struct KeyValueObservationTests {

    typealias Engine = EngineContractTests.Engine

    @Test("emits the current value, then follows set and remove", arguments: Engine.allCases)
    func follows(engine: Engine) async throws {
        let storage = try engine.storage()
        var values = storage.updates(of: Int.self, forKey: "n").makeAsyncIterator()
        #expect(try await values.next() == .some(nil))

        try await storage.set(1, forKey: "n")
        #expect(try await values.next() == 1)
        try await storage.set(2, forKey: "n")
        #expect(try await values.next() == 2)
        try await storage.remove(forKey: "n")
        #expect(try await values.next() == .some(nil))
    }

    @Test("removeAll and removeExpired reach key observers", arguments: Engine.allCases)
    func bulk(engine: Engine) async throws {
        let clock = TestDateClock()
        let storage = try engine.storage(clock: clock)
        try await storage.set(1, forKey: "n", expiration: .seconds(1))
        var values = storage.updates(of: Int.self, forKey: "n").makeAsyncIterator()
        #expect(try await values.next() == 1)

        clock.advance(by: 2)
        #expect(try await storage.removeExpired() == 1)
        #expect(try await values.next() == .some(nil))

        try await storage.set(2, forKey: "n")
        #expect(try await values.next() == 2)
        try await storage.removeAll()
        #expect(try await values.next() == .some(nil))
    }

    @Test("other keys and entities don't trigger it")
    func isolation() async throws {
        let storage = try makeStorage()
        let received = Counter()
        let token = storage.hub.subscribe(typeName: StorageKey.keyValue("a")) { _ in received.increment() }
        defer { storage.hub.unsubscribe(typeName: StorageKey.keyValue("a"), token: token) }

        try await storage.set(1, forKey: "b")
        try await storage.save(User.make())
        #expect(received.value == 0)
        try await storage.set(1, forKey: "a")
        #expect(received.value == 1)
    }

    @Test("an unreadable value ends the stream with the error")
    func unreadable() async throws {
        let storage = try makeStorage()
        try await storage.set("text", forKey: "k")
        var values = storage.updates(of: Int.self, forKey: "k").makeAsyncIterator()
        await #expect {
            _ = try await values.next()
        } throws: { ($0 as? LocalStorageError)?.code == .decodingFailed }
    }

    @Test("failed writes emit nothing, and cancelling unsubscribes")
    func failuresAndCancellation() async throws {
        let failing = LocalStorage(configuration: .inMemory, engine: ErrorTests.FailingEngine(), now: { Date() })
        let key = StorageKey.keyValue("k")
        let received = Counter()
        let token = failing.hub.subscribe(typeName: key) { _ in received.increment() }
        _ = try? await failing.set(1, forKey: "k")
        _ = try? await failing.remove(forKey: "k")
        #expect(received.value == 0)
        failing.hub.unsubscribe(typeName: key, token: token)

        let storage = try makeStorage()
        let task = Task { for try await _ in storage.updates(of: Int.self, forKey: "k") {} }
        while !storage.hub.hasObservers(key) { await Task.yield() }
        task.cancel()
        try await task.value
        while storage.hub.hasObservers(key) { await Task.yield() }
    }
}
