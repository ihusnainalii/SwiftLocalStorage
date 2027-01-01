# Roadmap

## Shipped

| Version | Highlights |
|---|---|
| **0.1.0** | SwiftData envelope store, entity CRUD, transactional batch save, key-value storage, `LocalRepository`, `LocalStorageError`, in-memory configuration, Swift Testing suite |
| **0.2.0** | `CacheExpiration`, lazy purge of expired records, `StorageMetadata`, `removeExpired()`, bulk delete, `StorageLogger` + `OSLogStorageLogger` |
| **0.2.1–0.2.3** | 96% coverage with a 90% floor, clean-architecture demo app, schema V2 (insertion sequence) with V1 migration |
| **0.3.0** | `FetchOptions` (sort, limit, offset in the store), `StorageSort`, 1-based `StoragePage`, closure filters on DTO fields |
| **0.4.0** | `changes(of:)` typed change feed, `updates(of:options:)` coalescing live query, `all(_:batchSize:)` batched iteration |
| **0.5.0** | `LocalStorageVersioned` DTOs, typed/raw `StorageMigration` steps, lazy write-back on read, `migrateAll`, `LocalStorageError.migrationFailed` |
| **0.6.0** | `LocalStorageIndexed` (up to 3 string/number indexes), in-store `matching:` filters, `orderedBy:`, counts and pages, automatic re-indexing, schema V3 |
| **1.0.0** | API freeze (CI breakage check), DocC catalog, benchmarks target, linear batch saves, multi-platform CI (iOS, macOS, tvOS, watchOS, visionOS) |
| **1.1.0** | Live queries over indexed filters, `hasPrefix` / `oneOf` string filters, batched `where:` and `migrateAll`, Actions on Node 24 |
| **1.2.0** | Sync foundation (preview): change journal, tombstones, conflict resolvers and a small adapter API; schema V4 |
| **1.3.0** | `SwiftLocalStorageCloudKit` adapter on `CKSyncEngine` (preview), optional iCloud sync in the demo |
| **1.4.0** | `@StoredQuery` for SwiftUI views, configurable store location (app group or folder) |
| **1.5.0** | `@StoredValue` for SwiftUI views, live streams of key-value entries |

## Exploring: optional sync (local-first)

Raised by the community after 1.1: keep SwiftLocalStorage the local source of truth and add an
**optional**, provider-agnostic sync layer on top, so apps get multi-device sync without accounts
or a server of their own.

| Phase | Scope |
|---|---|
| 1. Sync foundation (**built, preview**) | Types opt in to sync; local changes are recorded in a change journal in the same transaction as the write; deletes leave tombstones; a small adapter API (pending changes, acknowledge, apply remote) with per-type conflict resolution (last writer wins by default, custom merges). The core stays dependency-free. |
| 2. CloudKit adapter (**built, preview**) | The `SwiftLocalStorageCloudKit` library product on `CKSyncEngine`: private database, one zone, conflicts through the resolver, account and zone resets handled. Waiting on real-device validation. |
| 3. File-based adapters | A local or iCloud Drive folder first; Dropbox and Google Drive as separate packages. |

Cached (expiring) records and key-value entries stay device-local. Phase 1 ships as a preview
behind `@_spi(SwiftLocalStorageSync)`; it joins the stability promise once the CloudKit adapter
has proven the API. Phases 2 and 3 are a direction, not a commitment: feedback is welcome in
Discussions.

## Beyond 1.0 (candidates)

- A companion package with a generic cached repository (`cacheFirst`, `networkFirst`,
  `staleWhileRevalidate`) built on SwiftNetworkKit + SwiftLocalStorage.
- Alternative engines (SQLite, file-based). The engine protocol stays internal in 1.x, so a public
  engine is a 2.0 candidate.
- Optional encryption at rest.

Have feedback? Open a [Discussion](https://github.com/ihusnainalii/SwiftLocalStorage/discussions).
