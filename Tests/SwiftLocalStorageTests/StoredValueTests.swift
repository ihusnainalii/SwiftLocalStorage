#if canImport(SwiftUI)
import Foundation
import SwiftUI
import Testing
@_spi(SwiftLocalStorageTesting) @testable import SwiftLocalStorage

@MainActor @Suite("StoredValue")
struct StoredValueTests {

    private typealias Loader = StoredValueLoader<Int>
    private struct Failure: Error {}

    /// A loaded loader for "n" in `storage`.
    private func loaded(_ storage: LocalStorage, default value: Int = 0) async throws -> Loader {
        let loader = Loader(default: value)
        loader.follow("n", in: storage)
        try await eventually { loader.isEditable }
        return loader
    }

    /// Time for a wrong result to show up.
    private func settle() async throws { try await Task.sleep(for: .milliseconds(50)) }

    // MARK: Loading

    @Test("shows the default without saving it, then follows the store")
    func loading() async throws {
        let storage = try makeStorage()
        let loader = Loader(default: 7)
        #expect(loader.isLoading && !loader.isEditable && loader.value == 7)

        loader.follow("n", in: storage)
        try await eventually { !loader.isLoading }
        #expect(loader.isEditable && loader.value == 7)
        #expect(try await storage.get(Int.self, forKey: "n") == nil)

        try await storage.set(1, forKey: "n")
        try await eventually { loader.value == 1 }
        try await storage.remove(forKey: "n")
        try await eventually { loader.value == 7 }
    }

    @Test("a new key or storage loads the new entry and ignores changes until then")
    func replaces() async throws {
        let (first, second) = (try makeStorage(), try makeStorage())
        try await first.set(1, forKey: "n")
        try await first.set(2, forKey: "m")
        try await second.set(3, forKey: "m")
        let loader = try await loaded(first)
        #expect(loader.value == 1)

        loader.follow("m", in: first)
        loader.set(99)
        #expect(loader.value == 1, "the old value stays until the new one arrives")
        try await eventually { loader.value == 2 }
        loader.follow("m", in: second)
        try await eventually { loader.value == 3 }
        #expect(try await first.get(Int.self, forKey: "m") == 2)
    }

    // MARK: Data safety

    @Test("a change before the first load is ignored")
    func earlyChange() async throws {
        let storage = try makeStorage()
        try await storage.set(42, forKey: "n")
        let loader = Loader(default: 0)
        loader.set(1)
        loader.follow("n", in: storage)
        loader.set(2)
        #expect(loader.value == 0)
        try await eventually { loader.value == 42 }
        try await settle()
        #expect(try await storage.get(Int.self, forKey: "n") == 42)
    }

    @Test("a change after a failed load leaves the unreadable data alone")
    func failedLoad() async throws {
        let storage = try makeStorage()
        try await storage.set("text", forKey: "n")
        let loader = Loader(default: 0)
        loader.follow("n", in: storage)
        try await eventually { loader.error != nil }
        #expect(!loader.isLoading && !loader.isEditable)

        loader.set(5)
        try await settle()
        #expect(loader.value == 0)
        #expect(try await storage.get(String.self, forKey: "n") == "text")
    }

    @Test("a value that becomes unreadable later stops being editable")
    func laterFailedLoad() async throws {
        let storage = try makeStorage()
        let loader = try await loaded(storage)
        try await storage.set("text", forKey: "n")
        try await eventually { !loader.isEditable }
        loader.set(5)
        try await settle()
        #expect(try await storage.get(String.self, forKey: "n") == "text")
    }

    // MARK: Saving

    @Test("rapid changes end on the last one, and no older value comes back")
    func rapidChanges() async throws {
        let storage = try makeStorage()
        let loader = try await loaded(storage)
        for value in 1...100 {
            loader.set(value)
            await Task.yield()
            #expect(loader.value == value)
        }
        try await eventually { try await storage.get(Int.self, forKey: "n") == 100 }
        for _ in 0..<20 {
            #expect(loader.value == 100)
            try await Task.sleep(for: .milliseconds(5))
        }
        try await storage.set(5, forKey: "n")
        try await eventually { loader.value == 5 }
    }

    @Test("changes made during a save are combined into one")
    func combines() async throws {
        let store = Store()
        let loader = Loader(default: 0)
        loader.follow("n", in: try makeStorage(), access: store.access)
        try await eventually { loader.isEditable }

        store.hold()
        loader.set(1)
        try await eventually { store.saves == [1] }
        for value in 2...5 { loader.set(value) }
        store.release()
        try await eventually { store.saves == [1, 5] && store.value == 5 }
    }

    @Test("a failed save restores the stored value and keeps the error until a save succeeds")
    func failedSave() async throws {
        let store = Store(value: 1)
        let loader = Loader(default: 0)
        loader.follow("n", in: try makeStorage(), access: store.access)
        try await eventually { loader.value == 1 }

        store.failure = Failure()
        loader.set(2)
        #expect(loader.value == 2)
        try await eventually { loader.value == 1 && loader.error is Failure }
        #expect(loader.isEditable)

        store.failure = nil
        loader.set(3)
        try await eventually { loader.error == nil && store.value == 3 }
        #expect(loader.value == 3)
    }

    @Test("a change is saved even if the loader is released")
    func savesAfterRelease() async throws {
        let storage = try makeStorage()
        var loader: Loader? = try await loaded(storage)
        loader?.set(9)
        let released = { [weak loader] in loader }
        loader = nil
        try await eventually { try await storage.get(Int.self, forKey: "n") == 9 }
        try await eventually { released() == nil }
        try await eventually { !storage.hub.hasObservers(StorageKey.keyValue("n")) }
    }

    @Test("a pending change goes to the old key")
    func pendingAcrossKeys() async throws {
        let storage = try makeStorage()
        let old = Store()
        let loader = Loader(default: 0)
        loader.follow("n", in: storage, access: old.access)
        try await eventually { loader.isEditable }
        old.hold()
        loader.set(1)
        try await eventually { old.saves == [1] }
        loader.set(2)

        try await storage.set(50, forKey: "m")
        loader.follow("m", in: storage)
        try await eventually { loader.value == 50 }
        old.release()
        try await eventually { old.value == 2 }
        try await settle()
        #expect(loader.value == 50)
        #expect(try await storage.get(Int.self, forKey: "m") == 50)
    }

    @Test("two loaders of one key stay in sync")
    func twoObservers() async throws {
        let storage = try makeStorage()
        let (a, b) = (try await loaded(storage), try await loaded(storage))
        a.set(4)
        try await eventually { b.value == 4 }
        b.set(6)
        try await eventually { a.value == 6 }
    }

    @Test("a failed save for the old key doesn't show on the new one")
    func oldFailure() async throws {
        let storage = try makeStorage()
        let old = Store()
        let loader = Loader(default: 0)
        loader.follow("n", in: storage, access: old.access)
        try await eventually { loader.isEditable }
        old.hold()
        old.failure = Failure()
        loader.set(1)
        try await eventually { old.saves == [1] }

        loader.follow("m", in: storage)
        try await eventually { loader.isEditable }
        old.release()
        try await settle()
        #expect(loader.error == nil)
    }

    // MARK: Optionals

    @Test("nil removes the entry; other values read back as the wrapped type")
    func optionals() async throws {
        let storage = try makeStorage()
        let loader = StoredValueLoader<String?>(default: nil)
        loader.follow("s", in: storage)
        try await eventually { loader.isEditable }

        loader.set("a")
        try await eventually { try await storage.get(String.self, forKey: "s") == "a" }
        #expect(try await storage.engine.record(forKey: StorageKey.keyValue("s"))?.typeName == "Swift.String")
        loader.set(nil)
        try await eventually { try await storage.get(String.self, forKey: "s") == nil }
        #expect(try await storage.engine.record(forKey: StorageKey.keyValue("s")) == nil)
        #expect(loader.value == nil)
    }

    @Test("removing an entry with a default shows the default again")
    func optionalWithDefault() async throws {
        let storage = try makeStorage()
        try await storage.set("a", forKey: "s")
        let loader = StoredValueLoader<String?>(default: "d")
        loader.follow("s", in: storage)
        try await eventually { loader.value == "a" }
        loader.set(nil)
        try await eventually { loader.value == "d" }
    }

    private struct ThemeV1: Codable, Sendable, LocalStorageNaming {
        static let storageTypeName = "Theme"
        var name: String
    }

    private struct ThemeV2: Codable, Sendable, Equatable, LocalStorageNaming, LocalStorageVersioned {
        static let storageTypeName = "Theme"
        static let storageVersion = 2
        var title: String
    }

    @Test("an optional versioned value migrates and keeps its version")
    func optionalMigration() async throws {
        let step = StorageMigration(ThemeV2.self, from: 1) { (old: ThemeV1) in ThemeV2(title: old.name) }
        let storage = LocalStorage(
            configuration: .init(migrations: [step]), engine: InMemoryStorageEngine(), now: { Date() })
        try await storage.set(ThemeV1(name: "dark"), forKey: "t")
        let loader = StoredValueLoader<ThemeV2?>(default: nil)
        loader.follow("t", in: storage)
        try await eventually { loader.value == ThemeV2(title: "dark") }
        loader.set(ThemeV2(title: "light"))
        try await eventually { try await storage.get(ThemeV2.self, forKey: "t")?.title == "light" }
    }

    // MARK: In a view

    #if os(macOS)
    private struct Probe: View {
        @StoredValue("n") private var number = 1
        @StoredValue("none") private var none: String?
        // `= nil` picks the general initializer, so it is tested on purpose.
        // swiftlint:disable:next implicit_optional_initialization
        @StoredValue("nilDefault") private var nilDefault: String? = nil
        let seen: @MainActor (Int, StoredValue<Int>.Status, Binding<Int>, Binding<String?>) -> Void

        var body: some View {
            seen(number, _number.status, $number, $nilDefault)
            return Text("\(number) \(none ?? "")")
        }
    }

    @Test("a hosted view loads, edits through its binding and follows the store")
    func hosted() async throws {
        let storage = try makeStorage()
        try await storage.set(2, forKey: "n")
        try await storage.set("x", forKey: "nilDefault")
        var number = 0
        var status: StoredValue<Int>.Status?
        var (binding, text): (Binding<Int>?, Binding<String?>?)
        let host = NSHostingView(
            rootView: Probe { (number, status, binding, text) = ($0, $1, $2, $3) }.localStorage(storage))
        host.frame = .init(x: 0, y: 0, width: 100, height: 100)
        func rendered(_ condition: () -> Bool) -> Bool {
            host.layoutSubtreeIfNeeded()
            return condition()
        }

        try await eventually { rendered { number == 2 && text?.wrappedValue == "x" } }
        #expect(status?.isEditable == true && status?.isLoading == false && status?.error == nil)

        binding?.wrappedValue = 3
        try await eventually { rendered { number == 3 } }
        try await eventually { try await storage.get(Int.self, forKey: "n") == 3 }

        text?.wrappedValue = nil
        try await eventually { try await storage.engine.record(forKey: StorageKey.keyValue("nilDefault")) == nil }
    }
    #endif
}

/// A store for one value whose saves can be held or made to fail.
@MainActor private final class Store {
    var value: Int?
    var failure: (any Error)?
    private(set) var saves: [Int] = []
    private var gate: (stream: AsyncStream<Void>, continuation: AsyncStream<Void>.Continuation)?

    init(value: Int? = nil) { self.value = value }

    func hold() { gate = AsyncStream.makeStream() }

    func release() {
        gate?.continuation.finish()
        gate = nil
    }

    var access: StoredValueLoader<Int>.Access {
        .init(
            updates: {
                AsyncThrowingStream { continuation in
                    Task { @MainActor in continuation.yield(self.value) }
                }
            },
            save: { try await self.save($0) })
    }

    private func save(_ new: Int) async throws {
        saves.append(new)
        if let gate { for await _ in gate.stream {} }
        if let failure { throw failure }
        value = new
    }
}
#endif
