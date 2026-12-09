import CloudKit
import Foundation
import Testing
@_spi(SwiftLocalStorageTesting) @_spi(SwiftLocalStorageSync) import SwiftLocalStorage
@_spi(SwiftLocalStorageSync) @testable import SwiftLocalStorageCloudKit

/// What can run without an iCloud container: the adapter only touches CloudKit in `start()`.
@Suite("CloudKit adapter")
struct AdapterTests {

    @Test("an adapter that was never started is inert")
    func idleAdapter() async throws {
        let adapter = CloudKitSyncAdapter(storage: cloudDevice(), containerIdentifier: "iCloud.example.test")
        try await adapter.syncNow()  // no engine yet: nothing to do
        await adapter.stop()  // stopping a stopped adapter is fine
        _ = adapter.events
    }

    @Test("CloudKit account changes map to adapter events")
    func accountChanges() {
        let user = CKRecord.ID(recordName: "user")
        let other = CKRecord.ID(recordName: "other")
        #expect(EngineDelegate.accountChange(.signIn(currentUser: user)) == .signedIn)
        #expect(EngineDelegate.accountChange(.signOut(previousUser: user)) == .signedOut)
        #expect(EngineDelegate.accountChange(.switchAccounts(previousUser: user, currentUser: other)) == .switched)
    }
}
