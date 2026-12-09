# Syncing (Preview)

Journal local changes so a sync adapter can move them between devices.

## Overview

SwiftLocalStorage stays the local source of truth. Types you opt in are **journaled**: every
save and delete is recorded in the same transaction as the write, and deletes leave tombstones. A
sync adapter (for example a CloudKit adapter) reads the journal, pushes it, and applies what
arrives from other devices. The core resolves conflicts and never talks to a network.

This is a **preview**: the API is behind `@_spi(SwiftLocalStorageSync)` and may change before it is
covered by the stability promise.

```swift
@_spi(SwiftLocalStorageSync) import SwiftLocalStorage
```

## Opt a type in

```swift
struct Note: Codable, Identifiable, Sendable, LocalStorageSyncable {
    static var storageTypeName: String { "Note" }   // required: the same name in every target
    let id: UUID                                    // IDs must be unique across devices
    var title: String
}

var configuration = LocalStorageConfiguration()
configuration.syncedTypes = [Note.self]
let storage = try LocalStorage(configuration: configuration)
```

Records saved before you opted in are queued with `storage.sync.enqueueExisting(Note.self)`.

These never sync:
- records saved with an expiration (cached data is device-local);
- key-value entries;
- types not in `syncedTypes`.

`removeAll()` is a local reset: it clears the journal and adapter state and deletes nothing
remotely.

## Resolve conflicts

A conflict is a pending local change meeting a remote change to the same record. The default,
`lastWriterWins`, keeps the newer side, with ties going to the remote. In a delete versus an
edit, the edit wins. Override `resolve(_:)` to merge:

```swift
static func resolve(_ conflict: SyncConflict<Note>) -> SyncResolution<Note> {
    guard let local = conflict.local, let remote = conflict.remote else { return conflict.lastWriterWins }
    var merged = remote
    merged.tags = Array(Set(local.tags).union(remote.tags))
    return .merged(merged)
}
```

`conflict.base` is the version both sides last agreed on, for three-way merges.

## Write an adapter

An adapter only moves bytes:

```swift
let outgoing = try await storage.sync.pendingChanges(limit: 200)
// send them; for each accepted one:
try await storage.sync.acknowledge(accepted)          // key, revision, the remote's new tag
// for what arrived:
try await storage.sync.apply(incoming)                // conflicts resolved, observers notified
try await storage.sync.setState(cursor, named: "my-adapter")   // after apply returns
```

- **Acknowledgements:** they carry the revision that was pushed, so an edit made during the
  push stays pending.
- **Echoes:** remote changes that repeat the version this device already synced are skipped.
- **Newer payloads:** a payload from a newer app version is stored untouched, never dropped.

## Use the CloudKit adapter

The `SwiftLocalStorageCloudKit` product implements this API on Apple's `CKSyncEngine`, syncing
through the user's private iCloud database:

```swift
let cloud = CloudKitSyncAdapter(storage: storage, containerIdentifier: "iCloud.com.example.notes")
await cloud.start()
```

The app needs the iCloud capability (CloudKit) with that container, and Background Modes with
remote notifications.

For tests, `SyncLoopback` (behind `@_spi(SwiftLocalStorageTesting)`) is an in-process backend
that rejects stale pushes the way CloudKit does. Use it to run two-device scenarios.
