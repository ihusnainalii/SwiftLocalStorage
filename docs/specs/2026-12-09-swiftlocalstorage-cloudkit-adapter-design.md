# SwiftLocalStorage CloudKit Adapter: Design Spec

**Status:** Approved · **Date:** 2026-12-09 · **Target:** `v1.3.0` (preview) · **Branch:** `feat/cloudkit-adapter`

Phase 2 of the optional sync layer. It builds on the 1.2 sync foundation (`docs/specs/2026-12-08-swiftlocalstorage-v1.2-sync-foundation-design.md`).

## 1. Goal

Multi-device sync through the user's own iCloud. There are no accounts and no app server, and no
SwiftData or CloudKit types appear in app models. The adapter only translates between Apple's
`CKSyncEngine` and `storage.sync`. The journal, tombstones and conflict resolution stay in the core.

## 2. Decisions

| Question | Decision |
|---|---|
| Packaging | A second library product, `SwiftLocalStorageCloudKit`, in this package. CloudKit is an Apple framework, so there are still zero third-party dependencies; apps that don't import the product never link CloudKit. |
| Database | The **private** database only, in one custom zone (`SwiftLocalStorage`). Sharing and the public database are out of scope. |
| Engine | `CKSyncEngine` (iOS 17 / macOS 14 / tvOS 17 / watchOS 10 / visionOS 1, the package floor). It handles scheduling, retries, push, batching and account changes. |
| Stability | Preview: every public declaration is behind `@_spi(SwiftLocalStorageSync)`, like the foundation. |
| Validation | CI tests run against a fake engine. Real iCloud is checked in the demo app on the maintainer's devices, using a documented checklist. |

## 3. Public API (SPI)

```swift
import SwiftLocalStorageCloudKit   // with @_spi(SwiftLocalStorageSync) on both imports

let cloud = CloudKitSyncAdapter(storage: storage, containerIdentifier: "iCloud.com.example.notes")
await cloud.start()                 // creates the zone if needed, resumes from saved state, syncs automatically
try await cloud.syncNow()           // fetch, then send (pull-to-refresh, "sync now" buttons)
await cloud.stop()                  // stops automatic syncing; local data is untouched
for await event in cloud.events { … }   // CloudKitSyncEvent
```

`CloudKitSyncEvent` has these cases:
- `.syncing`
- `.upToDate`
- `.failed(any Error)`
- `.accountChanged(AccountChange)`, where `AccountChange` is `.signedIn`, `.signedOut` or `.switched`.

## 4. Record mapping

| CloudKit | Value |
|---|---|
| Zone | `CKRecordZone(zoneName: "SwiftLocalStorage")` in the private database |
| Record type | `SLSRecord`, one type for every synced Swift type, so a single schema needs deploying |
| Record name | The record key `e|<storageTypeName>|<id>`. If it exceeds 255 UTF-8 bytes: `h|` plus the SHA-256 hex of the key, with the key stored in a `key` field. |
| Fields | `key` (String), `typeName` (String), `schemaVersion` (Int64), `modifiedAt` (Date), and either `payload` (Bytes) or `payloadAsset` (CKAsset) |
| Large payloads | Payloads over 700 KB go into a temporary file wrapped in a `CKAsset` (records are capped at about 1 MB). |
| `remoteTag` | The record's archived system fields (`encodeSystemFields(with:)`). Outgoing records are rebuilt from them, so a save carries CloudKit's change tag and stale saves fail with `serverRecordChanged`. |

## 5. Flow

| Engine callback / event | Adapter action |
|---|---|
| `start()` | Load the `CKSyncEngine.State.Serialization` saved under the state name `cloudkit`. Create the engine with `automaticallySync`. Ensure the zone exists (a pending database change). Add every journal key to the engine's pending record changes. |
| Journal changes (core stream, §6) | Add the changed keys to the engine's pending changes, so it schedules a send. |
| `nextRecordZoneChangeBatch` | Read `storage.sync.pendingChanges`, build an `SLSRecord` for each upsert, and a record ID to delete for each tombstone. Remember `key → revision` for the in-flight batch. |
| `.sentRecordZoneChanges` | For saved records and deleted IDs: `acknowledge(key, revision, systemFields)`. For a failed save: see the table below. |
| `.fetchedRecordZoneChanges` | Modifications become `RemoteSyncChange.upsert` (payload from `payload` or the asset file); deletions become `.delete`. Then `storage.sync.apply`. |
| `.stateUpdate` | `storage.sync.setState(serialization, named: "cloudkit")`. CKSyncEngine sends it after the fetch it describes, so the cursor is never saved ahead of the data. |
| `.accountChange` | Sign-out or switch: stop, then clear the adapter state and the sync metadata. Local records stay, and the journal is re-seeded from local data on the next start, so the new account receives them. Emit `.accountChanged`. Sign-in: re-seed and start. |
| `willFetch` / `didFetch` / `willSend` / `didSend` | Emit `.syncing` and `.upToDate` events. |

Failed record saves:

| `CKError` | Action |
|---|---|
| `serverRecordChanged` | `apply` the server record as a remote change (the type's resolver runs), then re-add the key as pending. |
| `zoneNotFound`, `userDeletedZone` | Re-create the zone, then re-add the key. |
| `unknownItem` | The record was deleted on the server: drop the tag, then re-add the key so it is created again. |
| Any other error | Leave it pending, emit `.failed`, and let CKSyncEngine retry. |

Failed deletes leave the tombstone pending, and the delete is retried.

## 6. Core additions (preview SPI)

- `storage.sync.journalChanges() -> AsyncStream<Void>`: fires after every write that changes the
  journal. It's how the adapter learns there is work to send.
- `storage.sync.resetSyncState()`: clears the journal, sync metadata and adapter state, keeping
  records. The adapter uses it on an account switch, followed by `enqueueExisting` for each
  synced type.

## 7. Testability

- `CloudKitSyncCoordinator` holds all the logic. It talks to the engine through a small protocol,
  `SyncEngineDriver`: add pending changes, fetch, send, and the state the coordinator reads.
- In production that protocol is backed by `CKSyncEngine`; in tests, by a fake that records calls
  and feeds events.
- `CKRecord`, `CKRecord.ID`, system-field archiving and `CKError` all work without iCloud, so CI
  can test:
  - mapping in both directions, including hashed names and assets;
  - batch building and acknowledgements;
  - each failed-save case;
  - fetch → apply, using two real `LocalStorage` instances as two devices;
  - state persistence and resume;
  - account changes and the journal stream.

## 8. Demo app

- Settings gets an **iCloud sync** toggle (off by default) and a status row fed by `events`.
- Notes are synced; the catalog cache stays local.
- The container identifier and team come from build settings. The maintainer sets them, and
  enables the iCloud capability (CloudKit) and Background Modes (remote notifications).
- `Examples/SwiftLocalStorageDemo/ICLOUD-TESTING.md` is a checklist: two devices or simulators
  signed in to the same Apple ID; create, edit, delete and conflict scenarios; going offline and
  back online; signing out; and deploying the schema to production before release.

## 9. Out of scope

Sharing (`CKShare`), the public database, more than one store per container, encrypted fields,
and syncing key-value entries.

## 10. Release

`v1.3.0`. The adapter is a preview and the foundation stays a preview. Both are promoted together
once real-device validation passes.
