# Changelog

All notable changes to this project are documented here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- Demo: the app and its tests also run on a Mac (Mac Catalyst).
- README: diagrams for iCloud sync, `@StoredValue`, the store's tables and how older stores upgrade.

### Changed
- Faster CI: the demo tests run on the Mac instead of in a simulator, CodeQL scans only the package, and "CI passed" no longer waits for the Xcode 27 job, which still runs and reports.

### Fixed
- SwiftUI tests could time out on a slow CI runner under the thread sanitizer.
- README: the architecture diagram and FAQ said the store uses schema V3. It has been V4 since 1.2.

## [1.5.0] - 2027-01-01

`@StoredValue` for SwiftUI and live key-value entries. The stable 1.x API is unchanged.

### Added
- `@StoredValue`: a SwiftUI property wrapper that reads, follows and saves one key-value entry, like `@AppStorage` for any `Codable` type. Changes made before the entry has loaded are ignored, so a default can't replace stored data.
- `updates(of:forKey:)`: a live stream of one key-value entry.
- README: a "What's new" section for the latest releases.
- Demo: the Inspector has a "Show storage log" switch kept by `@StoredValue`.
- Design spec for 1.5, live key-value entries (`docs/specs/2027-01-01-swiftlocalstorage-v1.5-live-key-value-design.md`).

### Changed
- Faster CI: a merge to `main` no longer repeats the Mac jobs its pull request just passed, platform and CodeQL builds compile each file once, and the demo tests use the simulator that ships with Xcode 16.4.
- The CodeQL scan runs on an Intel Mac runner, like the other Xcode 16.4 jobs. GitHub dropped the weekly scan on December 28 for lack of an Apple silicon runner.

## [1.4.0] - 2026-12-22

`@StoredQuery` for SwiftUI and a configurable store location. The stable 1.x API is unchanged.

### Added
- `@StoredQuery`: a SwiftUI property wrapper over live queries, with loading and error state. Set the storage once with `.localStorage(_:)`.
- `LocalStorageConfiguration.location`: open the store in an app group (`.appGroup`) or a folder of your choice (`.directory`). The default is unchanged.
- Demo: the Inspector lists the latest notes with `@StoredQuery`.
- CI also builds and tests the package on Xcode 27, next to the oldest supported toolchain (Xcode 16.4).

### Changed
- ROADMAP lists 1.2.0, 1.3.0 and 1.4.0 as shipped.
- CI and the release workflow run their Xcode 16.4 jobs on Intel Mac runners, because GitHub kept dropping them from the Apple silicon queue. The Xcode 27 job stays on Apple silicon and now builds visionOS, which Xcode 16.4 can't target on Intel.
- The demo job waits for its simulator before testing.

### Fixed
- Opening a store in an app with the iCloud entitlement, which the CloudKit adapter needs. SwiftData's default would try to mirror the store itself and reject its unique keys; mirroring is now always off.
- The "CI passed" check fails when a required job never ran. Jobs that GitHub abandoned for lack of a runner used to count as passing.
- CI no longer caches build output. A runner image update left stale compiled modules in the cache and failed the demo build, and the cache saved no measurable time.

## [1.3.1] - 2026-12-09

CI and licensing only; the library is unchanged from 1.3.0.

### Changed
- CI is faster to schedule: the macOS work runs as 3 jobs instead of 10 (build and test, Apple platforms with DocC, demo), lint and format run on Linux, build output is cached, and documentation-only changes skip the macOS jobs while the required "CI passed" check still reports.
- LICENSE names the copyright holder: Copyright 2026 Husnain Ali.

### Fixed
- Coverage script works when the build produces a single test bundle (Xcode 16.4 on CI): an empty `-object` list no longer trips `set -u` in the system bash 3.2. This had failed the coverage step since the CloudKit adapter merged.

## [1.3.0] - 2026-12-09

The CloudKit sync adapter (preview) and an optional iCloud sync switch in the demo. The stable 1.x API is unchanged.

### Added
- Design spec for the CloudKit adapter, sync Phase 2 (`docs/specs/2026-12-09-swiftlocalstorage-cloudkit-adapter-design.md`).
- Sync preview: `storage.sync.journalChanges()` (an `AsyncStream` that fires when the journal changes, so adapters know there is work) and `storage.sync.resetSyncState()` (clears journal, metadata and adapter state while keeping records).
- `SwiftLocalStorageCloudKit` library product (preview): `CloudKitRecordMapper` maps synced records to a single `SLSRecord` type in a private custom zone (payload or `CKAsset` above 700 KB, hashed record names for keys over 255 bytes, system fields as the remote tag).
- CloudKit adapter core (preview): `CloudKitSyncCoordinator` turns `CKSyncEngine` callbacks into `storage.sync` calls (batches from the journal, acknowledgements, stale saves merged through the resolver, missing zones re-created, server-deleted records created again, account changes reset sync state and re-queue local data), behind a `SyncEngineDriver` seam; `CloudKitSyncEvent`; core `storage.sync.enqueueAllExisting()`.
- `CloudKitSyncAdapter` (preview): owns a `CKSyncEngine` on the private database, resumes from saved state, follows the journal, handles zone deletion and account changes, and reports `CloudKitSyncEvent`s; `start()`, `stop()`, `syncNow()`. Builds for iOS, macOS, tvOS, watchOS and visionOS.
- Demo app: an "iCloud sync (preview)" section in Settings (switch, status, Sync now) syncing notes through `CloudKitSyncAdapter`; disabled until a container is configured (`SLS_CLOUDKIT_CONTAINER`), with `ICLOUD-TESTING.md` covering setup and ten two-device scenarios; 4 new demo tests (25 in total).

### Fixed
- Coverage script measures every test bundle (each test target now builds its own), so the CloudKit adapter is counted; adapter tests for the idle adapter and account-change mapping.

### Changed
- README, DocC *Syncing*, ROADMAP and the demo README document the CloudKit adapter.
- CI builds the CloudKit adapter for iOS, tvOS, watchOS and visionOS.

## [1.2.0] - 2026-12-08

An opt-in sync foundation (preview) and a searchable demo. The stable 1.x API is unchanged.

### Added
- Test: an indexed query skips a record that disappears between the stale-index scan and the re-index (covers the last untested branch of re-indexing).
- Design spec for 1.2, the sync foundation preview (`docs/specs/2026-12-08-swiftlocalstorage-v1.2-sync-foundation-design.md`), and a schema V3 store fixture written by 1.1.
- Sync foundation (preview, behind `@_spi(SwiftLocalStorageSync)`): `LocalStorageSyncable` types are journaled in the same transaction as their writes, with tombstones for deletes; `storage.sync` gives adapters `pendingChanges`, `acknowledge`, `apply` (conflicts resolved per type, last writer wins by default, an edit beats a delete, echoes skipped, newer payloads preserved), `enqueueExisting` and saved adapter state. Expiring records, key-value entries and unsynced types never sync; `removeAll()` is a local reset.
- `SyncLoopback` (testing SPI): an in-process sync backend that rejects stale pushes like CloudKit, and 23 two-device sync tests run on both engines.
- Docs: a *Syncing* DocC article and a README "Sync (preview)" section.

### Changed
- Demo app: the Notes list is a live indexed query with title-prefix search (`hasPrefix`, case-insensitive through a lowercased index) and a priority filter (`oneOf`), both running in the store; 5 new demo tests (21 in total).
- README (Swift Package Index badge, demo table), ROADMAP (optional sync explored in phases) and CONTRIBUTING (main is protected; changes land through pull requests).
- Internal store schema V4: empty sync tables (journal, per-record sync metadata, adapter state) next to the unchanged record table, through a lightweight V3 → V4 stage. Stores written by 0.1 through 1.1 open unchanged (new V3 fixture test).
- ROADMAP: sync Phase 1 is built and ships as a preview.

## [1.1.2] - 2026-09-27

Swift Package Index documentation and a CI fix; the library is unchanged from 1.1.1.

### Added
- `.spi.yml` so the Swift Package Index builds and hosts the DocC documentation (built on macOS, since SwiftData is Apple-only).

### Fixed
- CI no longer cancels runs on `main` when a newer commit is pushed; only superseded pull-request runs are cancelled, so every commit on `main` gets a complete result instead of a cancelled (red) check.

## [1.1.1] - 2026-09-27

Documentation and CI only; the library is unchanged from 1.1.0.

### Changed
- Docs and doc comments use plain punctuation: no em dashes or bullet separators; the README tagline reads as a sentence.

### Added
- README "How data flows": Mermaid diagrams of the save path, the read path (expiry, DTO migration, write-back) and live queries; also published to the wiki as "How It Works".

### Removed
- release-please (workflow job, config and manifest). Releases are cut by hand; publishing a GitHub Release now runs a workflow that re-checks the tag and attaches coverage and the static DocC site. It never commits or opens pull requests, so the Release check no longer fails on every push to `main`.

## [1.1.0] - 2026-09-26

### Added
- Design spec for 1.1, the query track (`docs/specs/2026-09-25-swiftlocalstorage-v1.1-queries-design.md`).
- `StorageFilter.hasPrefix(_:_:)` and `StorageFilter.oneOf(_:_:)` for string indexes, evaluated in the store. String conditions on one index intersect; a contradictory set (such as two different `equals`) now matches nothing instead of failing a precondition.
- `updates(of:matching:orderedBy:options:)`: live queries over indexed filters (emit now, then one in-store refetch per burst of writes), and `LocalRepository.updates(matching:orderedBy:options:)`.
- Benchmarks: "filter 1,000 by prefix" and "filter 1,000 by any-of" rows; `docs/benchmarks.md` refreshed for 1.1.

### Changed
- The SwiftData engine composes indexed queries from only the active conditions (built with `PredicateExpressions`) instead of one `#Predicate` with switched-off terms.
- `fetch(_:where:options:)` and `migrateAll(_:)` walk the type 500 records at a time instead of decoding every record at once; `where:` stops as soon as `offset + limit` matches are found. Results are unchanged. With the update-ordered sorts, a value updated during the walk can be seen twice or missed. Observation APIs moved to `LocalStorage+Observation.swift` (no API change).
- CI: GitHub Actions moved to their Node 24 majors (`checkout@v7`, `cache@v6`, `upload-artifact@v7`, `codecov-action@v7`, `release-please-action@v5`).
- README (filters table, live indexed queries, complete example now uses `updates(matching:orderedBy:)`, performance and limitations, upgrading row), DocC (*Indexed Fields*, *Observing Changes*, *Querying*) and ROADMAP updated for 1.1; release-please now also bumps the version shown in the README.

### Fixed
- Opening several stores at the same time could crash on macOS 15 (SwiftData raced while building the versioned schemas; seen as "model is still editable" followed by SIGABRT/SEGV under parallel tests). Container creation is now serialised process-wide.

## [1.0.0] - 2026-09-25

The API is now stable: every 1.x release stays source-compatible with this one.

### Added
- README: "API at a glance" reference tables, a compiled-and-run "Complete example" (versioned + indexed DTO, migration, cache refresh, live indexed SwiftUI list, launch maintenance), "Performance" cost table and "Upgrading" guide; refreshed architecture (schema V3, index slots, two kinds of versioning), core concepts, metadata `version`, configuration `migrations:`, testing clock injection, known limitations and FAQ.
- Design spec for 1.0, the API freeze (`docs/specs/2026-09-25-swiftlocalstorage-v1.0-design.md`).
- DocC catalog: landing page with every public type grouped by topic, and articles on getting started, querying, indexed fields, observing changes, migrating stored DTOs, testing and API stability.
- `SwiftLocalStorageBenchmarks` executable target (not a product; `swift run -c release SwiftLocalStorageBenchmarks`): save, fetch and delete at 1, 100 and 1,000 records, 1 MB and 10 MB payloads, and index versus closure filtering. Results are in `docs/benchmarks.md`.
- CI: an API breakage check (`swift package diagnose-api-breaking-changes` against the latest release) on every pull request, and a release build of the benchmarks target.

### Fixed
- CI: the package builds with Xcode 16.4 / Swift 6.1 again (SwiftData `MigrationStage` is not `Sendable`, so the schema migration stages are computed instead of stored statics); sources and tests pass SwiftLint and swift-format (6.1 and later) in strict mode.
- Batch saves are linear again: the SwiftData engine looks up every key of a batch in one fetch (chunked under SQLite's variable limit) instead of one fetch per record, which rescanned the pending inserts. Saving 1,000 records in one batch drops from ~1.5 s to ~150 ms.

### Changed
- README (1.0 stability promise, DocC link, benchmark figures, upgrading row), ROADMAP (1.0 shipped; a public engine moves to 2.0 candidates) and CONTRIBUTING (API breakage check, benchmarks); SECURITY supports 1.x.

## [0.6.0] - 2026-09-25

### Added
- Design spec for v0.6 indexed fields (`docs/specs/2026-09-25-swiftlocalstorage-v0.6-indexes-design.md`).
- `LocalStorageIndexed`: declare up to three indexed fields per type (`StorageIndex.string` / `.number` over `Int`, `Double`, `Float`, `Date`, `Bool`, …), stored next to each record.
- `fetch(_:matching:orderedBy:options:)`, `count(_:matching:)` and `page(_:matching:orderedBy:page:pageSize:)` with `StorageFilter` (`equals`, `atLeast`, `atMost`, `between`; ANDed) and `StorageIndexOrder`, all evaluated inside the store; repository equivalents.
- Automatic re-indexing: records saved before a type was indexed, or under a different declaration, are re-indexed on the next indexed query (tracked by a per-record index signature); DTO migration write-backs refresh index values.
- Index tests on both engines: string/number/Bool/Date/Double equality, ranges, ANDed and narrowed conditions, missing values, ordering with ties and nils, limit/offset/count/page, expiry, updates, re-indexing (unindexed records, changed and alternating declarations), migration write-back, repository; plus a live-query failure test.
- README "Indexed fields" section (declaration, filters table, missing values, re-indexing); roadmap, security policy and demo README updated for 0.6.

### Changed
- Internal SwiftData schema V3 (nullable index slots + signature) with a lightweight V2 → V3 stage; containers now open with a single `CurrentStorageSchema` alias shared with `StoredRecord`, so the two cannot drift.
- Schema migration tests now open real V1 and V2 store files (committed fixtures written by the old schemas) instead of creating old-schema containers in the test process.
- Demo app: `Product` declares `category` and `price` indexes; the Catalog filters and sorts by price in the store via `page(_:matching:orderedBy:page:pageSize:)`, so price order now holds across pages.

## [0.5.0] - 2026-09-25

### Added
- Design spec for v0.5 DTO migrations (`docs/specs/2026-09-25-swiftlocalstorage-v0.5-migrations-design.md`).
- `LocalStorageVersioned` to declare a DTO's current version (unversioned types are version 1) and `StorageMigration` steps (typed `Old → New`, or raw payload) registered in `LocalStorageConfiguration.migrations`.
- Reads upgrade older records through the step chain and write the upgraded payload back once, keeping timestamps and emitting no change events; `migrateAll(_:)` upgrades a whole type eagerly.
- `StorageMetadata.version` and `StorageMigrationError` (`missingStep`, `storedVersionNewer`).
- Migration tests on both engines: versions on save, typed + raw chains, once-only write-back with preserved timestamps, list/page/filter reads, no events, missing step, newer record, throwing step, wrong shape, key-value, `migrateAll`, legacy records.
- README "Migrating stored DTOs" section and `migrationFailed` in the error table; roadmap, security policy and demo README updated for 0.5.

### Changed
- **Breaking (pre-1.0):** `LocalStorageError` gains `migrationFailed(key:underlying:)` (and `Code.migrationFailed`); exhaustive switches need the new case.
- Internal: records now store their DTO version (the existing `schemaVersion` column) on insert and update; new engine `rewrite(key:payload:schemaVersion:)` for migration write-backs.
- Demo app: `Note` gains a required `priority` (stored version 2) with a v1 → v2 `StorageMigration`, so notes saved by earlier demo builds upgrade on first read; priority shows as a badge and is editable.

## [0.4.0] - 2026-09-25

### Added
- Design spec for v0.4 observation (`docs/specs/2026-09-25-swiftlocalstorage-v0.4-observation-design.md`).
- `changes(of:)` → `AsyncStream<StorageChange<T>>` with `.inserted`, `.updated`, `.deleted` (the stored value), `.cleared` and `.expired`, delivered after each write commits.
- `updates(of:options:)` → `AsyncThrowingStream<[T], Error>`: a live query that emits current results, then refetches after each change (bursts coalesced), built for SwiftUI `.task` loops.
- `all(_:batchSize:)` → `StorageSequence<T>`: iterate a large type oldest first, loading `batchSize` records per step.
- Repository equivalents: `changes()`, `updates(options:)`, `all(batchSize:)`.
- Observation tests on both engines: event kinds and order, stored values on delete, type isolation, no events on failure, unsubscribe on cancel/release, live-query re-emit and coalescing, batched iteration.
- README "Observation and SwiftUI" section (live query in `.task`, change-feed event table, batched iteration); roadmap, security policy and demo README updated for 0.4.

### Changed
- Internal: `StorageEngine.upsert` reports inserted keys so saves are classified as inserted/updated without extra reads; deletes read the stored value only when the type is observed.
- Demo app: Notes renders from a live query (`updates()`) with no manual reloads; the Inspector shows an app-lifetime live change feed merged from `changes(of:)` and refreshes counts on every change.

## [0.3.0] - 2026-09-25

### Added
- Design spec for v0.3 queries (`docs/specs/2026-09-25-swiftlocalstorage-v0.3-queries-design.md`).
- `FetchOptions` (`sort`, `limit`, `offset`) and `StorageSort` (`oldestFirst`, `newestFirst`, `recentlyUpdated`, `leastRecentlyUpdated`, ties broken by insertion order) via `fetch(_:options:)`; sorting and slicing run inside the store so only requested rows are decoded.
- `page(_:page:pageSize:sort:)` returning `StoragePage` (1-based `page`, `pageSize`, `totalCount`, `totalPages`, `hasNextPage`).
- `fetch(_:where:options:)` to filter on any DTO field with a Swift closure (in memory, after decoding), then sort and slice.
- Repository equivalents: `fetchAll(options:)`, `fetch(where:options:)`, `page(_:pageSize:sort:)`.
- Query tests on both engines (every sort, ties, limit/offset edges, expired exclusion, page math, filters, repository) and query logging tests.
- README "Queries: sorting, paging, filtering" section; roadmap, security policy and demo README updated for 0.3.

### Fixed
- SwiftData engine answers `limit: 0` with no rows (SwiftData treats `fetchLimit == 0` as unlimited).

### Changed
- Demo app: Catalog pages the cache 4 at a time with **Load more** (`page(_:page:pageSize:)`), filters by category (`fetch(_:where:)`), shows the empty state inside the list, and defaults the cache lifetime to 1 minute.

## [0.2.3] - 2026-09-25

### Fixed
- SwiftData engine: `fetch(_:)` returned records saved in the same batch (same `createdAt`) in random order. Records now carry an insertion `sequence` used as a tiebreaker, matching the in-memory engine and the documented insertion order.

### Changed
- Internal SwiftData schema V2 (adds `StoredRecord.sequence`); existing V1 stores upgrade automatically through a lightweight migration stage. No public API change.

### Added
- Regression tests: 50-record batch ordering on both engines, and a migration test that writes a real V1 store to disk and reopens it with the current schema.

## [0.2.2] - 2026-09-25

### Added
- Demo app `Examples/SwiftLocalStorageDemo`: a SwiftUI iOS app built with Clean Architecture + MVVM (Domain / Data / Presentation, `AppContainer` composition root) with Catalog (cache-first with expiry countdown), Notes (repository CRUD), Settings (key-value) and Inspector (counts, `removeExpired`, live storage log) tabs.
- Demo unit tests (Swift Testing) running the real repositories and view models on an in-memory store with an injected clock: cache-first, expiry, sorting, notes, settings, maintenance.
- CI job that builds and tests the demo app on the iOS Simulator.
- Demo app README (tabs, architecture, tests) and a Demo app section in the main README.

## [0.2.1] - 2026-09-25

### Added
- Engine contract suite run against both the SwiftData and in-memory engines, plus store-failure (`persistenceFailed`) and repository metadata tests.
- `scripts/coverage.sh`: runs tests with coverage, writes lcov/summary reports and fails below a 90% line-coverage floor (`COVERAGE_FLOOR` to override); CI runs it and posts the summary.

### Changed
- Internal: removed an unreachable `LocalStorageError` re-throw branch in the error mapper (no API change).

## [0.2.0] - 2026-09-25

### Added
- `CacheExpiration` (`.never`, `.seconds`, `.minutes`, `.hours`, `.days`, `.date`) on `save`, batch `save`, `set` and repository `save`; expired records read as absent and are purged lazily.
- `StorageMetadata` via `metadata(_:id:)` / `repository.metadata(id:)`: created/updated/expiry dates, payload size, `isExpired`.
- `removeExpired()` to reclaim space from expired records; returns the number deleted.
- Bulk `delete(_ values: [T])` and `repository.delete(_:)`.
- `StorageLogger` sink with `StorageLogLevel` (`none`, `error`, `info`, `debug`), `NoopStorageLogger` (default) and `OSLogStorageLogger`; configured via `LocalStorageConfiguration.logger` / `.logLevel`. Lines carry operation, key and byte count, never payloads or error descriptions.
- CI runs the test suite under ThreadSanitizer.
- Full public README (overview, architecture, every API area, expiration semantics, DTO evolution, errors, logging, testing, thread safety, SwiftNetworkKit integration, FAQ, versioning).
- `CONTRIBUTING.md` (branch naming, Conventional Commits, per-change changelog, release process), `SECURITY.md` and `ROADMAP.md`.

## [0.1.0] - 2026-09-25

### Added
- Design spec for v0.1–v0.2 (`docs/specs/2026-09-25-swiftlocalstorage-v0.2-design.md`).
- Swift package manifest (Swift 6 language mode; iOS 17, macOS 14, tvOS 17, watchOS 10, visionOS 1; zero dependencies).
- `StoredRecord` SwiftData envelope (schema V1 + migration plan), internal `StorageEngine` port, `SwiftDataEngine` (`@ModelActor`) and SPI `InMemoryStorageEngine`.
- `LocalStorageConfiguration` (`.inMemory`), pluggable `StorageEncoder` / `StorageDecoder` with JSON defaults, `LocalStorageNaming` for stable type names.
- `LocalStorage` façade: entity `save` (single + transactional batch), `fetch(_:id:)`, `fetch(_:)`, `count`, `exists`, `delete`, `deleteAll`; key-value `set` / `get` / `remove`; `removeAll`.
- `LocalStorageError` with a stable `Code` discriminant; missing records return `nil`, cancellation maps to `.cancelled`.
- `LocalRepository<Entity>` via `storage.repository(User.self)`.
- Swift Testing suites: entity CRUD, key-value, encoding round-trips, DTO evolution, key isolation, errors, cancellation, concurrency (100 parallel ops), repository.
- GitHub Actions CI: build with warnings as errors and run tests on macOS.
- README with installation, usage, key-value, repository, type naming and DTO evolution guidance.

[Unreleased]: https://github.com/ihusnainalii/SwiftLocalStorage/compare/v1.5.0...HEAD
[1.5.0]: https://github.com/ihusnainalii/SwiftLocalStorage/compare/v1.4.0...v1.5.0
[1.4.0]: https://github.com/ihusnainalii/SwiftLocalStorage/compare/v1.3.1...v1.4.0
[1.3.1]: https://github.com/ihusnainalii/SwiftLocalStorage/compare/v1.3.0...v1.3.1
[1.3.0]: https://github.com/ihusnainalii/SwiftLocalStorage/compare/v1.2.0...v1.3.0
[1.2.0]: https://github.com/ihusnainalii/SwiftLocalStorage/compare/v1.1.2...v1.2.0
[1.1.2]: https://github.com/ihusnainalii/SwiftLocalStorage/compare/v1.1.1...v1.1.2
[1.1.1]: https://github.com/ihusnainalii/SwiftLocalStorage/compare/v1.1.0...v1.1.1
[1.1.0]: https://github.com/ihusnainalii/SwiftLocalStorage/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/ihusnainalii/SwiftLocalStorage/compare/v0.6.0...v1.0.0
[0.6.0]: https://github.com/ihusnainalii/SwiftLocalStorage/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/ihusnainalii/SwiftLocalStorage/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/ihusnainalii/SwiftLocalStorage/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/ihusnainalii/SwiftLocalStorage/compare/v0.2.3...v0.3.0
[0.2.3]: https://github.com/ihusnainalii/SwiftLocalStorage/compare/v0.2.2...v0.2.3
[0.2.2]: https://github.com/ihusnainalii/SwiftLocalStorage/compare/v0.2.1...v0.2.2
[0.2.1]: https://github.com/ihusnainalii/SwiftLocalStorage/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/ihusnainalii/SwiftLocalStorage/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/ihusnainalii/SwiftLocalStorage/releases/tag/v0.1.0
