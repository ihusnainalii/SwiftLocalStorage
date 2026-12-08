# SwiftLocalStorage 1.2: Sync Foundation Design Spec

**Status:** Approved (preview) · **Date:** 2026-12-08 · **Target:** `v1.2.0` · **Branch:** `feat/sync-foundation`

## 1. Goal

Make SwiftLocalStorage a solid base for local-first apps that sync. The idea came from the
community after 1.1: keep the local store as the source of truth, and let **optional adapters**
move changes to CloudKit, a folder, Dropbox and so on, with no accounts and no server of the
app's own. This release builds the provider-neutral foundation. Adapters come later
(CloudKit is next).

## 2. Preview status

Every new public declaration is behind `@_spi(SwiftLocalStorageSync)`. Apps opt in with
`@_spi(SwiftLocalStorageSync) import SwiftLocalStorage`. The API isn't covered by the 1.x
stability promise until the CloudKit adapter has proven it; then the SPI attribute comes off in a
minor release. Apps that don't use sync see no change.

## 3. Public API (SPI)

```swift
extension Note: LocalStorageSyncable {
    static var storageTypeName: String { "Note" }                    // required: names must match across targets
    static func resolve(_ c: SyncConflict<Note>) -> SyncResolution<Note> {   // optional; default below
        c.lastWriterWins
    }
}

var configuration = LocalStorageConfiguration()
configuration.syncedTypes = [Note.self]
let storage = try LocalStorage(configuration: configuration)

// An adapter's loop:
let outgoing = try await storage.sync.pendingChanges(limit: 200)
// ...send them, then:
try await storage.sync.acknowledge(results)           // [SyncAcknowledgement]
let report = try await storage.sync.apply(incoming)   // [RemoteSyncChange] -> SyncApplyReport
try await storage.sync.setState(cursor, named: "cloudkit")   // only after apply returns
```

Types: `LocalStorageSyncable`, `SyncConflict<T>`, `SyncResolution<T>` (`keepLocal`, `keepRemote`,
`merged(T)`, `delete`), `PendingSyncChange`, `SyncAcknowledgement`, `RemoteSyncChange`,
`SyncApplyReport`, `LocalStorageSync`.

## 4. Semantics

| Situation | Behaviour |
|---|---|
| Identity | The record key `e|<storageTypeName>|<id>`. IDs must be unique across devices (use UUIDs). |
| `save` of a synced type | Stored and journaled in the same transaction. Saving the same ID again keeps one journal entry, with a higher revision. |
| `save(…, expiration:)` | Never journaled: cached data is device-local. |
| `delete` / `deleteAll` of a synced type | Leaves a tombstone entry. A record never pushed is just dropped from the journal. |
| `removeAll()` | A local reset: records, journal, sync metadata and adapter state are all cleared. Nothing is propagated. |
| Unsynced types, key-value entries, DTO migration write-backs, `removeExpired()` | Not journaled. |
| `acknowledge` | Clears an entry only if its revision is unchanged since it was read; an edit made mid-push stays pending. Records the remote tag and the pushed payload as the merge base. |
| `apply`, nothing pending locally | The remote change fast-forwards: written or deleted without journaling. Observers get `.inserted` / `.updated` / `.deleted`. |
| `apply`, local change pending | Conflict: `T.resolve(SyncConflict(local, remote, base, …))`. `keepLocal` keeps the entry, rebased on the remote tag. `keepRemote` writes the remote version. `merged(v)` writes `v` and journals it. `delete` leaves a tombstone. |
| Default resolution | Last writer wins by modification time, with ties to remote. In delete vs edit, **the edit wins**. |
| Remote payload newer than the app, or undecodable | Stored as-is, never dropped. Reads report `migrationFailed`, as for any newer record. In a conflict, the remote wins. |
| Unregistered type in `apply` | Skipped and counted in the report. |
| A local write racing `apply` | `apply` re-resolves keys whose journal changed while it worked, so a newer local edit is never overwritten silently. |

## 5. Architecture

- Schema V4 adds three models next to the unchanged `StoredRecord`:
  - `SyncJournalEntry` (key, typeName, isDeletion, revision);
  - `SyncRecordMetadata` (key, remoteTag, basePayload, baseVersion, remoteModifiedAt);
  - `SyncStateEntry` (name, data), which also holds the persisted revision counter.
- V3 → V4 is a lightweight stage.
- Journal rows are written inside the same `ModelContext.save()` as the records they describe.
- The engine stays internal. New operations get default implementations so other test engines
  keep compiling.
- Conflict resolution runs in `LocalStorage`, where the registered types can decode; the engine
  applies a resolved batch in one transaction.

## 6. Out of scope

Any transport (the CloudKit adapter is the next phase), syncing key-value entries or expiring
records, field-level CRDTs, encryption, and background scheduling.

## 7. Testing

- Journal behaviour on both engines.
- A V3 → V4 fixture migration.
- Two-device scenarios through an in-process loopback "server" (SPI test helper):
  - create, then pull;
  - offline edits on both devices, converging;
  - the same note edited on both sides, under last writer wins and a custom merge;
  - delete vs edit;
  - tombstone propagation;
  - the ack race;
  - local-only data that never leaves the device;
  - a local reset on one device that doesn't affect the other;
  - a newer schema version preserved;
  - live queries updating after a remote apply.
- Coverage stays at or above 90%.
