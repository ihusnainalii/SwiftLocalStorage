import Foundation
import SwiftData
import Testing
@_spi(SwiftLocalStorageTesting) @testable import SwiftLocalStorage

@Suite("Store location")
struct LocationTests {

    private let folder = FileManager.default.temporaryDirectory.appending(path: "sls-\(UUID())/nested")

    private func open(
        _ location: StorageLocation, name: String = "Shared", now: @escaping @Sendable () -> Date = { Date() }
    ) throws -> LocalStorage {
        var configuration = LocalStorageConfiguration(name: name, migrations: [])
        configuration.location = location
        return try LocalStorage(configuration: configuration, now: now)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }

    @Test("a directory is created, holds <name>.store, and reopens with its data")
    func directory() async throws {
        defer { cleanUp() }
        let user = User.make()
        try await open(.directory(folder)).save(user)

        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "Shared.store").path))
        #expect(try await open(.directory(folder)).fetch(User.self) == [user])
        #expect(try await open(.directory(folder), name: "Other").fetch(User.self).isEmpty)
    }

    @Test("a second instance sees inserts, updates and deletes made by the first")
    func secondReader() async throws {
        defer { cleanUp() }
        let app = try open(.directory(folder))
        let widget = try open(.directory(folder))
        var user = User.make()

        try await app.save(user)
        #expect(try await widget.fetch(User.self) == [user])
        user.name = "Renamed"
        try await app.save(user)
        #expect(try await widget.fetch(User.self) == [user])
        try await app.delete(User.self, id: user.id)
        #expect(try await widget.fetch(User.self).isEmpty)
    }

    @Test("a reader that meets expired records leaves the writer working")
    func readerPurgesExpired() async throws {
        defer { cleanUp() }
        let clock = TestDateClock()
        let app = try open(.directory(folder), now: { clock.now })
        let widget = try open(.directory(folder), now: { clock.now })
        let old = User.make("Old")
        try await app.save(old, expiration: .seconds(1))
        #expect(try await app.fetch(User.self) == [old])
        clock.advance(by: 2)

        #expect(try await widget.fetch(User.self, id: old.id) == nil)
        #expect(try await widget.fetch(User.self).isEmpty)
        #expect(try await widget.removeExpired() <= 1)

        try await app.save(old)
        let new = User.make("New")
        try await app.save(new)
        #expect(try await app.fetch(User.self) == [old, new])
        #expect(try await widget.fetch(User.self) == [old, new])
    }

    @Test("a URL that isn't a file URL fails to open")
    func notAFile() throws {
        let url = try #require(URL(string: "https://example.com/store"))
        #expect {
            try open(.directory(url))
        } throws: { error in
            guard case .containerInitializationFailed(let underlying) = error as? LocalStorageError else {
                return false
            }
            return underlying as? StorageLocationError == .notAFileURL(url)
        }
    }

    @Test("automatic keeps SwiftData's own location, and in-memory ignores the location")
    func defaults() throws {
        let schema = Schema(versionedSchema: CurrentStorageSchema.self)
        let automatic = try SwiftDataEngine.modelConfiguration(for: .init(name: "Same"), schema: schema)
        #expect(automatic.url == ModelConfiguration("Same", schema: schema).url)

        var memory = LocalStorageConfiguration.inMemory
        memory.location = .directory(folder)
        #expect(try SwiftDataEngine.modelConfiguration(for: memory, schema: schema).isStoredInMemoryOnly)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}
