<p align="center">
  <img src="favicon.svg" alt="SwiftLocalStorage logo" width="128" height="128" />
</p>

<h1 align="center">SwiftLocalStorage</h1>

<p align="center">
  <strong>Type-safe, concurrency-safe local persistence and caching for Swift.</strong><br />
  Persist your existing <code>Codable</code> DTOs with SwiftData. No <code>@Model</code> entities to write.<br />
  No dependencies, built for Swift 6 concurrency, with cache expiry, indexed queries, live updates and DTO migrations.
</p>

<p align="center">
  <a href="https://github.com/ihusnainalii/SwiftLocalStorage/actions/workflows/ci.yml"><img src="https://github.com/ihusnainalii/SwiftLocalStorage/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="https://github.com/ihusnainalii/SwiftLocalStorage/releases"><img src="https://img.shields.io/github/v/release/ihusnainalii/SwiftLocalStorage" alt="Latest release" /></a>
  <a href="https://swift.org"><img src="https://img.shields.io/badge/Swift-6.0-orange.svg" alt="Swift 6" /></a>
  <a href="https://swift.org/package-manager"><img src="https://img.shields.io/badge/SPM-compatible-brightgreen.svg" alt="SPM" /></a>
  <a href="Package.swift"><img src="https://img.shields.io/badge/platforms-iOS%2017%20%7C%20macOS%2014%20%7C%20tvOS%2017%20%7C%20watchOS%2010%20%7C%20visionOS%201-lightgrey.svg" alt="Platforms" /></a>
  <a href="https://swiftpackageindex.com/ihusnainalii/SwiftLocalStorage"><img src="https://img.shields.io/badge/Swift%20Package%20Index-listed-F05138.svg" alt="Swift Package Index" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache%202.0-blue.svg" alt="License" /></a>
</p>

- **Version:** 1.5.0 (stable API: every 1.x release is source-compatible; see [Versioning](#versioning))
- **Docs:** DocC catalog in [`Sources/SwiftLocalStorage/SwiftLocalStorage.docc`](Sources/SwiftLocalStorage/SwiftLocalStorage.docc) (a static archive is attached to each release)
- **Swift:** 6.0 (`swift-tools-version:6.0`, Swift 6 language mode)
- **Platforms:** iOS 17+, macOS 14+, tvOS 17+, watchOS 10+, visionOS 1+
- **Distribution:** Swift Package Manager
- **License:** [Apache 2.0](LICENSE)

---

## Table of contents

- [What's new](#whats-new)
- [Overview](#overview)
- [Features](#features)
- [Requirements](#requirements)
- [Installation](#installation)
- [Quick start](#quick-start)
- [API at a glance](#api-at-a-glance)
- [Architecture](#architecture)
- [Core concepts](#core-concepts)
- [Entity storage](#entity-storage)
- [Key-value storage](#key-value-storage)
- [Repositories](#repositories)
- [Queries: sorting, paging, filtering](#queries-sorting-paging-filtering)
- [Indexed fields](#indexed-fields)
- [Observation and SwiftUI](#observation-and-swiftui)
- [Sync (preview)](#sync-preview)
- [Cache expiration](#cache-expiration)
- [Metadata](#metadata)
- [Configuration](#configuration)
- [Custom encoding](#custom-encoding)
- [Stable type names](#stable-type-names)
- [Evolving your DTOs](#evolving-your-dtos)
- [Error handling](#error-handling)
- [Logging](#logging)
- [Testing and mocking](#testing-and-mocking)
- [Thread safety](#thread-safety)
- [Performance](#performance)
- [Using it with SwiftNetworkKit](#using-it-with-swiftnetworkkit)
- [Complete example](#complete-example)
- [Demo app](#demo-app)
- [Best practices](#best-practices)
- [Known limitations](#known-limitations)
- [FAQ](#faq)
- [Communication](#communication)
- [Upgrading](#upgrading)
- [Versioning](#versioning)
- [Roadmap](#roadmap)
- [Contributing](#contributing)
- [Security policy](#security-policy)
- [License](#license)
- [Author](#author)

---

## What's new

**1.5.0: live key-value entries**

- [`@StoredValue`](#key-value-storage) reads, follows and saves one entry from a SwiftUI view, like
  `@AppStorage` for any `Codable` type.
- `updates(of:forKey:)` streams one entry: the value now, then after every change.
- Changes made before an entry has loaded are ignored, so a default can't replace stored data.

```swift
@StoredValue("settings") private var settings = AppSettings(darkMode: false, fontSize: 14)
```

**1.4.0: SwiftUI queries and store location**

- [`@StoredQuery`](#observation-and-swiftui) shows a live query in a SwiftUI view, with loading and
  error state.
- The store can live in an app group or a folder you choose (see [Configuration](#configuration)).
- Apps with the iCloud entitlement can open their store again.

Updating needs no code changes. See [Upgrading](#upgrading) and the full [CHANGELOG](CHANGELOG.md).

---

## Overview

SwiftData is a great persistence engine, but it asks you to model your data as `@Model` classes.
Most apps already have a perfectly good model: the `Codable` structs their API returns. Mirroring
every DTO as a `@Model` entity doubles the model layer and couples it to SwiftData.

SwiftLocalStorage keeps your DTO as the single source of truth:

```swift
struct User: Codable, Identifiable, Sendable {
    let id: UUID
    let name: String
}

let storage = try LocalStorage()
try await storage.save(user, expiration: .hours(1))
let cached = try await storage.fetch(User.self, id: user.id)   // User?
```

SwiftData stays an implementation detail. Your app never touches a `ModelContainer`, a
`ModelContext` or a `@Model` type, and the public API does not depend on SwiftData, so the storage
engine can change without breaking you.

It is the persistence counterpart to
[SwiftNetworkKit](https://github.com/ihusnainalii/SwiftNetworkKit): the same conventions, and a
natural fit for caching the DTOs that SwiftNetworkKit decodes.

---

## Features

| Area | What you get |
|---|---|
| **Entity storage** | `save`, batch `save` (single transaction), `fetch` by ID, fetch all, `count`, `exists`, `delete`, bulk `delete`, `deleteAll` for any `Identifiable & Codable` type |
| **Key-value storage** | `set` / `get` / `remove` for any `Codable` value under a string key, a live stream per key, and `@StoredValue` for SwiftUI views |
| **Repositories** | `storage.repository(User.self)`, a typed handle without the `T.self` noise |
| **Queries** | Four sort orders, `limit` / `offset` pushed down to SwiftData, 1-based pages with totals, and closure filters on any DTO field |
| **Indexed fields** | Declare up to three fields per type; `matching:` filters, `orderedBy:`, counts and pages on them run inside SwiftData |
| **Observation** | Typed change feeds (`AsyncStream`), coalescing live queries, `@StoredQuery` for SwiftUI views, and batched iteration of large types |
| **Cache expiration** | `.seconds`, `.minutes`, `.hours`, `.days`, `.date`, `.never`; expired records read as absent and are purged lazily; `removeExpired()` |
| **Metadata** | created/updated/expiry dates, payload size, stored DTO version and expiry state per record |
| **Isolation** | Types sharing an ID never collide; entities and key-value entries live in separate namespaces |
| **Concurrency** | Swift 6 strict concurrency; SwiftData access confined to a `@ModelActor`; safe to call from any task |
| **Errors** | One `LocalStorageError` with a stable `Code`; no SwiftData error leaks out; missing data is `nil`, not an error |
| **Pluggable coding** | `StorageEncoder` / `StorageDecoder` protocols with JSON defaults |
| **Logging** | `StorageLogger` sink with level filtering and an `os.Logger` implementation; payloads are never logged |
| **Testability** | `.inMemory` configuration and an `InMemoryStorageEngine` test double |
| **Migrations** | Versioned DTOs with typed or raw upgrade steps, applied lazily on read or eagerly with `migrateAll`; the internal store schema migrates through a `SchemaMigrationPlan` |

---

## Requirements

| | Minimum |
|---|---|
| Swift | 6.0 |
| Xcode | 16.0 |
| iOS / iPadOS | 17.0 |
| macOS | 14.0 |
| tvOS | 17.0 |
| watchOS | 10.0 |
| visionOS | 1.0 |

These are SwiftData's minimum platforms. Linux and Windows are not supported because SwiftData is
Apple-only.

---

## Installation

### Swift Package Manager (Package.swift)

```swift
dependencies: [
    .package(url: "https://github.com/ihusnainalii/SwiftLocalStorage.git", from: "1.5.0"),
],
targets: [
    .target(name: "MyApp", dependencies: ["SwiftLocalStorage"]),
]
```

### Xcode

**File ▸ Add Package Dependencies…**, paste
`https://github.com/ihusnainalii/SwiftLocalStorage.git`, choose **Up to Next Major Version** from
`1.5.0`, and add the `SwiftLocalStorage` library to your target.

---

## Quick start

```swift
import SwiftLocalStorage

struct Product: Codable, Identifiable, Sendable {
    let id: Int
    let name: String
    let price: Double
}

// 1. Open a store (once, e.g. in your app's composition root).
let storage = try LocalStorage()

// 2. Save.
try await storage.save(product)
try await storage.save(products)                           // one transaction
try await storage.save(product, expiration: .minutes(10))  // cache entry

// 3. Read.
let product  = try await storage.fetch(Product.self, id: 42)   // Product?
let products = try await storage.fetch(Product.self)           // [Product]

// 4. Delete.
try await storage.delete(Product.self, id: 42)
```

---

## API at a glance

Every call is `async`, and every call except the streaming ones `throws` a `LocalStorageError`.

| Task | `LocalStorage` | `LocalRepository<T>` |
|---|---|---|
| Save (insert or replace) | `save(value, expiration:)`, `save([values], expiration:)` | `save(_:expiration:)` |
| Read one | `fetch(T.self, id:)` → `T?` | `fetch(id:)` |
| Read all | `fetch(T.self)`, `fetch(T.self, options:)` | `fetchAll()`, `fetchAll(options:)` |
| Filter (closure, in memory) | `fetch(T.self, where:options:)` | `fetch(where:options:)` |
| Filter / order (indexed, in store) | `fetch(T.self, matching:orderedBy:options:)` | `fetch(matching:orderedBy:options:)` |
| Page | `page(T.self, page:pageSize:sort:)`, `page(T.self, matching:orderedBy:page:pageSize:)` | `page(_:pageSize:sort:)`, `page(matching:…)` |
| Count / exists | `count(T.self)`, `count(T.self, matching:)`, `exists(T.self, id:)` | `count()`, `count(matching:)`, `exists(id:)` |
| Delete | `delete(T.self, id:)`, `delete([values])`, `deleteAll(T.self)` | `delete(id:)`, `delete(_:)`, `deleteAll()` |
| Metadata | `metadata(T.self, id:)` → `StorageMetadata?` | `metadata(id:)` |
| Observe | `changes(of:)`, `updates(of:options:)`, `updates(of:matching:orderedBy:options:)`, `all(_:batchSize:)`, `@StoredQuery` in SwiftUI | `changes()`, `updates(options:)`, `updates(matching:…)`, `all(batchSize:)` |
| Key-value | `set(_:forKey:expiration:)`, `get(_:forKey:)`, `remove(forKey:)`, `updates(of:forKey:)`, `@StoredValue` in SwiftUI | not available |
| Maintenance | `removeExpired()`, `removeAll()`, `migrateAll(T.self)` | not available |

| Protocol your type can adopt | Purpose |
|---|---|
| `LocalStorageNaming` | Pin a stable storage name (`static var storageTypeName`) |
| `LocalStorageVersioned` | Declare the DTO's stored version (`static var storageVersion`) for [migrations](#migrating-stored-dtos) |
| `LocalStorageIndexed` | Declare up to three [indexed fields](#indexed-fields) (`static var storageIndexes`) |

---

## Architecture

```mermaid
flowchart TD
    App["Your app"]
    subgraph Core["SwiftLocalStorage"]
        UI["@StoredQuery<br/>@StoredValue"]
        LS["LocalStorage<br/>LocalRepository"]
        Sync["Sync API<br/>(preview)"]
        Port["StorageEngine<br/>(protocol)"]
        SD["SwiftDataEngine<br/>(actor)"]
        Mem["In-memory engine<br/>(for tests)"]
    end
    subgraph Cloud["SwiftLocalStorageCloudKit (preview)"]
        CK["CloudKitSyncAdapter"]
    end
    Store[("SwiftData store<br/>schema V4")]
    iCloud[("User's private<br/>iCloud")]
    App --> UI --> LS
    App --> LS
    App -.->|optional| CK
    CK --> Sync --> LS
    LS --> Port
    Port --> SD --> Store
    Port --> Mem
    CK <--> iCloud
```

- **`LocalStorage` does the thinking.** It handles encoding, keys, expiry, migrations, change events,
  errors and logging. The engine protocol below it is internal and deals only in keys and bytes.
- **One table for your data.** Every value is a `StoredRecord` row: a unique `key`, a `kind`, the type
  name, the encoded `payload`, the payload's DTO `schemaVersion`, `createdAt` / `updatedAt` /
  `expiresAt`, an insertion `sequence` that keeps same-instant records in the order they were saved,
  and three string plus three number **index slots** with the signature of the index declaration
  that filled them. Adding a new DTO type never changes the SwiftData schema.
- **Two kinds of versioning.** The *store* schema (V1 → V2 → V3 → V4) migrates through a SwiftData
  `SchemaMigrationPlan` when the store opens. *Your DTOs* migrate record by record through
  `StorageMigration` steps when they are read.
- **Encoding happens outside the actor.** `LocalStorage` encodes and decodes; the engine only moves
  bytes. That keeps the actor's critical section short and the engine free of generics.
- **Only value snapshots leave the actor.** Live `@Model` objects never cross an isolation boundary.

### The store

Your values live in `StoredRecord`. The other three tables belong to sync and stay empty until you
use it. The tables share record keys but have no database relationships, because a queued deletion
outlives its record.

```mermaid
erDiagram
    StoredRecord |o..o| SyncJournalEntry : "same key"
    StoredRecord |o..o| SyncRecordMetadata : "same key"
    StoredRecord {
        String key UK "type and ID, or the key-value key"
        String kind "entity or key-value"
        String typeName
        Data payload "your encoded value"
        Int schemaVersion "your type's version"
        Date createdAt
        Date updatedAt
        Date expiresAt "optional"
        Int sequence "insertion order"
        String s0_s1_s2 "three string index slots"
        Double n0_n1_n2 "three number index slots"
        String indexSignature "optional"
    }
    SyncJournalEntry {
        String key UK
        String typeName
        Bool isDeletion
        Int revision "increases with every change"
    }
    SyncRecordMetadata {
        String key UK
        Data remoteTag "the server's version"
        Data basePayload "last synced value, for merging"
        Int baseVersion
        Date remoteModifiedAt
    }
    SyncStateEntry {
        String name UK
        Data data "sync position and counters"
    }
```

Older stores upgrade when they open, one step at a time, and keep their records:

```mermaid
flowchart LR
    V1["V1<br/>0.1 to 0.2.2<br/>records"] -->|"adds insertion order"| V2["V2<br/>0.2.3 to 0.5"]
    V2 -->|"adds index slots"| V3["V3<br/>0.6 to 1.1"]
    V3 -->|"adds three sync tables"| V4["V4<br/>1.2 and later"]
```

### How data flows

**Saving.** Encoding runs on your task, so the storage actor only ever handles bytes. A batch is
written in one transaction, and observers hear about it only after the commit.

```mermaid
flowchart LR
    A["save(value)"] --> B["Encode the DTO<br/>on the caller's task"]
    B --> C["Compute index values<br/>(indexed types only)"]
    C --> D["Engine upsert, one transaction:<br/>the record, plus a queued change<br/>if the type syncs"]
    D -->|committed| E["Publish .inserted / .updated"]
    D -->|committed, type syncs| S["Tell the sync adapter<br/>there is work to send"]
    D -->|failed| F["Throw LocalStorageError<br/>nothing written, no events"]
```

Only permanent values of types registered for [sync](#sync-preview) are queued. Values that expire
stay on the device.

**Reading.** An expired record reads as missing and is deleted on the spot. A record saved by an
older app version is upgraded through your migration steps, decoded, and saved back once, keeping
its timestamps and sending no change events.

```mermaid
flowchart TD
    A["fetch(User.self, id:)"] --> B{"Record stored?"}
    B -->|no| N["return nil"]
    B -->|yes| C{"Expired?"}
    C -->|yes| D["Delete it"] --> N
    C -->|no| E{"Saved with the current<br/>DTO version?"}
    E -->|yes| G["Decode"] --> R["return value"]
    E -->|no| M["Run migration steps<br/>old version → current"]
    M --> H["Decode"]
    H --> W["Save the upgraded record back<br/>same timestamps, no events"]
    W --> R
    M -.->|step missing or throws| X["Throw migrationFailed<br/>record left untouched"]
```

**Live queries.** `updates(of:)` subscribes before its first fetch, so no write slips through the
gap. Writes that land while a refetch is running collapse into one more refetch.

```mermaid
sequenceDiagram
    participant View as SwiftUI .task
    participant Live as updates(of:)
    participant Store as LocalStorage
    View->>Live: for try await results
    Live->>Store: subscribe to changes, then fetch
    Store-->>View: current results
    Note over Store: save, save, delete (a burst of writes)
    Store-->>Live: change signal (a burst coalesces into one)
    Live->>Store: fetch again (in-store filter for matching: queries)
    Store-->>View: updated results
    View-->>Live: view disappears, task cancelled
    Live->>Store: unsubscribe
```

---

## Core concepts

| Concept | Meaning |
|---|---|
| **Entity** | An `Identifiable & Codable & Sendable` value, addressed by its type and `id` |
| **Key-value entry** | Any `Codable & Sendable` value, addressed by a string key |
| **Record key** | `e\|<type name>\|<id>` for entities, `kv\|<key>` for key-value entries |
| **Type name** | `String(reflecting: T.self)` (module-qualified) unless the type adopts `LocalStorageNaming` |
| **Live record** | A record that has no expiry, or whose expiry is still in the future |
| **DTO version** | The version a payload was written with: `T.storageVersion`, or 1 when `T` isn't `LocalStorageVersioned` |
| **Index signature** | The `name:kind` list of a type's index declaration, stored per record to detect stale index values |

---

## Entity storage

Any `Identifiable & Codable & Sendable` type works. The `id` can be any type whose
`String(describing:)` is unique per value: `UUID`, `Int`, `String`, and so on.

```swift
try await storage.save(user)                    // insert, or replace the same ID
try await storage.save([alice, bob])            // all-or-nothing transaction

let user   = try await storage.fetch(User.self, id: id)   // nil when missing or expired
let users  = try await storage.fetch(User.self)           // oldest first
let count  = try await storage.count(User.self)
let exists = try await storage.exists(User.self, id: id)

try await storage.delete(User.self, id: id)     // no-op when missing
try await storage.delete([alice, bob])          // bulk delete by ID
try await storage.deleteAll(User.self)          // one type only
try await storage.removeAll()                   // everything in the store
```

Saving an existing ID replaces its payload and expiry and bumps `updatedAt`. `createdAt` is kept.

---

## Key-value storage

For preferences, feature flags, timestamps, onboarding state and other small values:

```swift
struct AppSettings: Codable, Sendable {
    var darkMode: Bool
    var fontSize: Int
}

try await storage.set(AppSettings(darkMode: true, fontSize: 14), forKey: "settings")
let settings = try await storage.get(AppSettings.self, forKey: "settings")   // AppSettings?
try await storage.set(Date(), forKey: "lastSync")
try await storage.remove(forKey: "settings")
```

**In a view:** `@StoredValue` works like `@AppStorage`, for any `Codable` type. It reads the entry,
follows it, and saves what the view changes. Set the storage once near the root with
`.localStorage(storage)`:

```swift
struct SettingsView: View {
    @StoredValue("settings") private var settings = AppSettings(darkMode: false, fontSize: 14)
    @StoredValue("lastSync") private var lastSync: Date?

    var body: some View {
        Form {
            Toggle("Dark mode", isOn: $settings.darkMode)
            Button("Forget last sync") { lastSync = nil }   // nil removes the entry
        }
        .disabled(!_settings.status.isEditable || !_lastSync.status.isEditable)
    }
}
```

- The default shows while nothing is stored. It isn't saved by itself.
- Changes made before the entry has loaded, or after it failed to load, are **ignored**, so a
  default can't replace stored data. Disable controls until `status.isEditable` is `true`.
- A change shows at once and is saved in the background, without an expiration. If the save fails,
  the stored value comes back and `status.error` holds the failure.
- A change can be lost if the app is killed right after it. Use `try await storage.set` for a value
  that must be saved before you continue.
- When two views change the same key, the last save wins for the whole value.

It either follows the stored value or saves your change, never both at once, so an older stored value
can't replace a newer one on screen:

```mermaid
stateDiagram-v2
    state "Loading, changes are ignored" as Loading
    state "Following the stored value, changes allowed" as Following
    state "Saving, only the newest change is kept" as Saving
    state "Failed to load, changes are ignored" as Failed
    [*] --> Loading
    Loading --> Following: loaded, or nothing stored
    Loading --> Failed: can't be read
    Following --> Saving: the view changes the value
    Saving --> Saving: changed again
    Saving --> Following: saved or failed, so read the entry again
    Following --> Failed: a later read fails
    Failed --> Loading: the key or storage changes
```

**As a stream:** `updates(of:forKey:)` yields the value now and after every change, and `nil` when
nothing is stored:

```swift
for try await settings in storage.updates(of: AppSettings.self, forKey: "settings") {
    apply(settings)   // AppSettings?
}
```

> [!WARNING]
> Key-value storage is **not** a secret store. Records are stored unencrypted in the app's
> container. Keep access tokens, passwords and keys in the Keychain.

---

## Repositories

A repository is a `LocalStorage` scoped to one type:

```swift
let users = storage.repository(User.self)

try await users.save(user)
try await users.save([alice, bob], expiration: .hours(1))
let one  = try await users.fetch(id: id)
let all  = try await users.fetchAll()
let meta = try await users.metadata(id: id)
try await users.delete(id: id)
try await users.deleteAll()
```

`LocalRepository` is a lightweight `Sendable` struct. Create it wherever you need it, or inject it
into a feature so the feature only sees its own type. It mirrors every entity call on
`LocalStorage`, including queries, indexed queries and observation. See
[API at a glance](#api-at-a-glance).

---

## Queries: sorting, paging, filtering

```swift
// Sort and slice inside the store: only the requested rows are loaded and decoded.
let latest = try await storage.fetch(User.self, options: FetchOptions(sort: .newestFirst, limit: 20))
let next   = try await storage.fetch(User.self, options: FetchOptions(limit: 20, offset: 20))

// Pages are 1-based and carry totals for paging UI.
let page = try await storage.page(User.self, page: 1, pageSize: 50)
page.items        // [User]
page.totalCount   // live users across all pages
page.totalPages
page.hasNextPage

// Filter on any DTO field with a Swift closure, then sort and slice.
let admins = try await storage.fetch(
    User.self, where: { $0.role == .admin },
    options: FetchOptions(sort: .recentlyUpdated, limit: 10)
)
```

| `StorageSort` | Order |
|---|---|
| `.oldestFirst` (default) | first saved first |
| `.newestFirst` | last saved first |
| `.recentlyUpdated` | most recently saved or updated first |
| `.leastRecentlyUpdated` | least recently updated first |

Ties, such as records saved in the same batch, are broken by insertion order, so every order is
stable. Expired records never appear in results, counts or page totals.

> [!NOTE]
> DTO fields live inside encoded payloads, so `fetch(_:where:)` decodes values in memory, 500 at a
> time, stopping once it has `offset + limit` matches. Sorting, `limit`, `offset` and `page` run
> inside the store and load only the requested rows. For hot filters and sorts on DTO fields, use
> [indexed fields](#indexed-fields).

Repositories have the same calls: `fetchAll(options:)`, `fetch(where:options:)` and
`page(_:pageSize:sort:)`.

---

## Indexed fields

Declare up to three fields per type. Their values are stored next to each record, so filters,
ordering, counts and pages on them run inside SwiftData, and only the rows you get back are decoded.

```swift
extension User: LocalStorageIndexed {
    static var storageIndexes: [StorageIndex<User>] {
        [
            .string("role") { $0.role.rawValue },
            .number("age") { $0.age },              // Int, Double, Float, Date or Bool
            .number("lastSeen") { $0.lastSeen },   // optional: nil means "no value"
        ]
    }
}

let admins = try await storage.fetch(
    User.self,
    matching: [.equals("role", "admin"), .atLeast("age", 18)],   // conditions are ANDed
    orderedBy: .descending("lastSeen"),
    options: FetchOptions(limit: 20)
)
let adults = try await storage.count(User.self, matching: [.atLeast("age", 18)])
let page   = try await storage.page(User.self, matching: [.between("age", 18...30)],
                                    orderedBy: .ascending("age"), page: 1, pageSize: 50)
```

| Filter | Matches |
|---|---|
| `.equals(name, "text")` | string index equal to the value |
| `.equals(name, 42)` / `true` / a `Date` | number index equal to the value |
| `.atLeast(name, value)` / `.atMost(name, value)` | number index ≥ / ≤ the value |
| `.between(name, lower...upper)` | number index within the range |
| `.hasPrefix(name, "ad")` | string index starting with the text (case-sensitive; `""` matches any value) |
| `.oneOf(name, ["a", "b"])` | string index equal to any listed value (an empty list matches nothing) |

- **Missing values:** a record whose indexed value is `nil` never matches a condition on that
  index. It sorts first ascending and last descending, and ties keep insertion order.
- **Adding or changing indexes is safe.** Records saved before the type was indexed, or under a
  different declaration, are re-indexed automatically on the next indexed query. DTO migrations
  refresh index values too.
- Closures make computed indexes easy, for example `.string("email") { $0.email.lowercased() }`.
- **Several conditions on one string index intersect**, so `equals("role", "a")` plus
  `equals("role", "b")` matches nothing.
- **Live indexed queries:** `updates(of:matching:orderedBy:options:)` emits now, then reruns the
  indexed query in the store after each burst of writes.
- Repositories have the same calls: `fetch(matching:orderedBy:options:)`, `count(matching:)`,
  `page(matching:orderedBy:page:pageSize:)` and `updates(matching:orderedBy:options:)`.

---

## Observation and SwiftUI

**In a view:** `@StoredQuery` keeps a list in sync with the store. Set the storage once near the
root, then declare what each view shows:

```swift
ContentView().localStorage(storage)

struct UsersView: View {
    @StoredQuery(User.self, options: FetchOptions(sort: .newestFirst)) private var users

    var body: some View {
        List(users) { Text($0.name) }
            .overlay { if $users.isLoading { ProgressView() } }
    }
}
```

Indexed types can filter and order in the store:
`@StoredQuery(User.self, matching: [.equals("role", "admin")], orderedBy: .ascending("name"))`.
`$users.error` holds a failure, and the last values stay on screen. When a view passes in new
filters or options, the query restarts and the old values stay until the new ones arrive.

**Live query as a stream:** the same results outside a view, or when you want to drive the state
yourself:

```swift
struct UsersView: View {
    let storage: LocalStorage
    @State private var users: [User] = []

    var body: some View {
        List(users) { Text($0.name) }
            .task {
                do {
                    for try await latest in storage.updates(of: User.self, options: FetchOptions(sort: .newestFirst)) {
                        users = latest
                    }
                } catch {
                    // LocalStorageError, e.g. a record that no longer decodes
                }
            }
    }
}
```

The loop ends when the view disappears, because SwiftUI cancels `.task`. Bursts of writes
are coalesced into one refetch. For indexed types,
`updates(of:matching:orderedBy:options:)` does the same with an in-store filter, so only the
matching rows are decoded.

**Change feed:** each change as a typed event:

```swift
for await change in storage.changes(of: User.self) {
    switch change {
    case .inserted(let user):  print("new", user.name)
    case .updated(let user):   print("changed", user.name)
    case .deleted(let user):   print("removed", user.name)   // the value as it was stored
    case .cleared:             print("deleteAll or removeAll")
    case .expired:             print("removeExpired purged records")
    }
}
```

| Write | Event |
|---|---|
| `save` of a new / existing ID | `.inserted` / `.updated` (one per value, in order, for batches) |
| `delete(_:id:)`, `delete([T])` | `.deleted(storedValue)` for each record that existed |
| `deleteAll(T.self)` | `.cleared` for `T` |
| `removeAll()` | `.cleared` for every observed type |
| `removeExpired()` removing records | `.expired` for every observed type |

Events are delivered after the write commits. Failed writes, lazy expiry on read, and writes made by
*another* `LocalStorage` instance don't produce events. Key-value entries have their own stream,
`updates(of:forKey:)` (see [Key-value storage](#key-value-storage)).

**Large types:** `all(_:batchSize:)` loads one batch per step instead of everything at once:

```swift
for try await user in storage.all(User.self, batchSize: 200) {
    try await export(user)
}
```

Repositories have `changes()`, `updates(options:)` and `all(batchSize:)`.

---

## Sync (preview)

SwiftLocalStorage can journal local changes so a **sync adapter** moves them between devices. The
store stays the source of truth, and there are no accounts or servers of your own. The CloudKit
adapter ships with it.

```swift
@_spi(SwiftLocalStorageSync) import SwiftLocalStorage

extension Note: LocalStorageSyncable {
    static var storageTypeName: String { "Note" }   // the same name in every target
}

var configuration = LocalStorageConfiguration()
configuration.syncedTypes = [Note.self]
let storage = try LocalStorage(configuration: configuration)
```

- **Journaled in the same transaction.** Saves and deletes of synced types are recorded with the
  write itself, and deletes leave tombstones. Cached records (saved with an expiration), key-value
  entries and unsynced types stay on the device.
- **Conflicts are resolved for you.** The default is last writer wins, and an edit beats a
  delete. Override `resolve(_:)` to merge, with the last synced version available as `base`.
- **Adapters only move bytes:** `pendingChanges`, `acknowledge`, `apply` and a saved cursor. See
  the *Syncing* article in the DocC catalog. `SyncLoopback` runs two-device scenarios in tests.
- **`removeAll()` is a local reset.** Nothing is deleted on other devices.

**CloudKit adapter.** The `SwiftLocalStorageCloudKit` product syncs through the user's private
iCloud with Apple's `CKSyncEngine`. Only apps that import it link CloudKit.

```swift
@_spi(SwiftLocalStorageSync) import SwiftLocalStorageCloudKit

let cloud = CloudKitSyncAdapter(storage: storage, containerIdentifier: "iCloud.com.example.notes")
await cloud.start()                    // resumes, creates its zone, follows local changes
for await event in cloud.events { … }  // syncing, upToDate, failed, accountChanged
```

- All synced types share one record type (`SLSRecord`) in one private zone. Large payloads go
  into a `CKAsset`.
- Stale saves are merged through your resolver, a deleted zone is re-created and re-uploaded,
  and an iCloud account switch keeps local data and uploads it to the new account.
- The demo app has an "iCloud sync" switch; `Examples/SwiftLocalStorageDemo/ICLOUD-TESTING.md`
  walks through setup and two-device scenarios.

**Sending.** The queue lives in the store, so changes made offline are still sent after the app is
opened again.

```mermaid
sequenceDiagram
    participant App
    participant Store as LocalStorage
    participant CK as CloudKitSyncAdapter
    participant Cloud as iCloud
    App->>Store: save or delete a synced value
    Note over Store: the change is queued in the same transaction
    Store-->>CK: there is work to send
    CK->>Store: read queued changes
    CK->>Cloud: send up to 200 at a time
    alt accepted
        Cloud-->>CK: saved
        CK->>Store: remove from the queue, unless edited again since
    else a newer version is already there
        Cloud-->>CK: rejected, with the newer version
        CK->>Store: resolve the conflict
        Note over Store,CK: whatever is still queued is sent again
    end
```

**Receiving.** Changes from other devices are applied in one transaction, and observers are told as
for local writes.

```mermaid
flowchart TD
    A["A change arrives from iCloud"] --> B{"Is this version<br/>already here?"}
    B -->|yes| Z["Nothing to do"]
    B -->|no| C{"Is a local change to the<br/>same record still queued?"}
    C -->|no| R["Take the remote version"]
    C -->|yes| D["Your type's resolve function gets the<br/>local, remote and last synced versions"]
    D -->|keepRemote| R
    D -->|keepLocal| L["Keep the local version<br/>and send it again"]
    D -->|merged| M["Save the merged value<br/>and send it"]
    D -->|delete| X["Delete it here and in iCloud"]
```

The API (foundation and adapter) is a preview behind `@_spi(SwiftLocalStorageSync)`. It joins the
1.x stability promise once real-device testing of the CloudKit adapter is complete.

---

## Cache expiration

Pass an expiration to any save:

```swift
try await storage.save(user, expiration: .minutes(10))
try await storage.save(feed, expiration: .hours(1))
try await storage.set(config, forKey: "remoteConfig", expiration: .days(1))
try await storage.save(banner, expiration: .date(campaignEnd))
try await storage.save(profile)                           // .never (the default)
```

| Operation | Behavior with an expired record |
|---|---|
| `fetch(_:id:)`, `get(_:forKey:)` | returns `nil`, and deletes the record |
| `fetch(_:)` | skips it, and deletes it |
| `count(_:)`, `exists(_:id:)` | does not count it |
| `metadata(_:id:)` | still returns it, with `isExpired == true` |
| `removeExpired()` | deletes every expired record and returns how many |

Re-saving a value replaces its expiry, so saving a fresh network response renews the cache entry.
Reads already purge the expired records they touch, so `removeExpired()` is only needed to reclaim
space, for example on launch or when the app moves to the background:

```swift
let purged = try await storage.removeExpired()
```

---

## Metadata

```swift
if let meta = try await storage.metadata(User.self, id: id) {
    meta.createdAt   // first save
    meta.updatedAt   // last save
    meta.expiresAt   // nil = never
    meta.size        // encoded payload size in bytes
    meta.version     // DTO version the payload was stored with
    meta.isExpired
}
```

This is useful for "last updated" labels, refresh decisions, and debugging cache behavior.

---

## Configuration

```swift
let storage = try LocalStorage(configuration: .init(
    name: "MyApp",                        // distinct names are distinct stores
    isStoredInMemoryOnly: false,
    encoder: JSONStorageEncoder(),
    decoder: JSONStorageDecoder(),
    logger: OSLogStorageLogger(subsystem: "com.example.myapp"),
    logLevel: .info,
    migrations: []                        // StorageMigration steps, see "Migrating stored DTOs"
))

// Tests and SwiftUI previews: nothing touches the file system.
let preview = try LocalStorage(configuration: .inMemory)
```

### Sharing a store with widgets and extensions

By default SwiftData picks the location: the app group container if the app has the App Groups
entitlement, otherwise Application Support. Set `location` to choose it yourself:

```swift
var configuration = LocalStorageConfiguration(name: "MyApp")
configuration.location = .appGroup("group.com.example.myapp")   // or .directory(folderURL)
let storage = try LocalStorage(configuration: configuration)
```

- **Let one process write**, normally the app, and let the others read. The store keeps its
  insertion counter in memory, so two writing processes can hand out the same position.
- **Change events don't cross processes.** Reload widgets with WidgetKit after a write.
- **Changing the location opens a new, empty store.** Existing data isn't moved.
- If the group has no container (usually a missing entitlement), opening throws
  `containerInitializationFailed` with `StorageLocationError.appGroupUnavailable`.

Open **one** `LocalStorage` per store name and share it. It is `Sendable`, so you can pass it
anywhere, including across actors.

---

## Custom encoding

Encoding is pluggable. Conform to `StorageEncoder` / `StorageDecoder`, for example to use a custom
date strategy or a binary format:

```swift
struct ISO8601Encoder: StorageEncoder {
    func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }
}

struct ISO8601Decoder: StorageDecoder {
    func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
}

let storage = try LocalStorage(configuration: .init(encoder: ISO8601Encoder(), decoder: ISO8601Decoder()))
```

Changing the encoding of an existing store makes older records undecodable, so choose a format
before you ship.

---

## Stable type names

Records are keyed by the type's module-qualified name, such as `MyApp.User`. This prevents two
`User` types in different modules from colliding. The downside is that **renaming or moving a type
orphans its stored records**. Pin a name before you ship:

```swift
extension User: LocalStorageNaming {
    static var storageTypeName: String { "User" }
}
```

---

## Evolving your DTOs

Your DTOs are stored as encoded bytes, so they must stay `Codable`-compatible across app versions.

| Change | Result |
|---|---|
| Add an **optional** property | ✅ Old records decode; the new property is `nil` |
| Add a property with a default in a custom `init(from:)` | ✅ Old records decode |
| Remove a property | ✅ The extra key is ignored |
| Add a **required** property | ❌ Old records throw `decodingFailed`, unless you add a [migration](#migrating-stored-dtos) |
| Rename a property or change its type | ❌ Old records throw `decodingFailed`, unless you add a migration |
| Rename the type without `LocalStorageNaming` | ⚠️ Old records become unreachable |

For cached data, the simplest fix is often to catch `decodingFailed`, delete the record, and
refetch. For user data, use a migration.

### Migrating stored DTOs

Declare the DTO's version, and register one step per version bump. Types that don't adopt
`LocalStorageVersioned` are version 1, and so is every record written before 0.5.

```swift
struct User: Codable, Identifiable, Sendable, LocalStorageNaming, LocalStorageVersioned {
    static var storageTypeName: String { "User" }
    static var storageVersion: Int { 3 }
    let id: UUID
    var fullName: String
    var role: String
}

let storage = try LocalStorage(configuration: .init(migrations: [
    // Typed step: decode the old shape, return the next one.
    StorageMigration(User.self, from: 1) { (old: UserV1) in
        UserV2(id: old.id, fullName: old.name)
    },
    // Raw step: edit the encoded payload when the old type no longer exists in code.
    StorageMigration(User.self, from: 2) { json in
        var object = try JSONSerialization.jsonObject(with: json) as! [String: Any]
        object["role"] = "member"
        return try JSONSerialization.data(withJSONObject: object)
    },
]))
```

- **Reads migrate lazily.** Reading an older record runs the steps `v → v+1 → … → current`, decodes
  the result, and writes the upgraded payload back once. The write-back keeps `createdAt`,
  `updatedAt` and expiry, and it doesn't emit change events.
- **Or migrate eagerly** with `try await storage.migrateAll(User.self)`, for example at launch after
  a release. It returns how many records it upgraded.
- **Failures leave the record untouched** and throw `LocalStorageError.migrationFailed(key:underlying:)`.
  `underlying` is `StorageMigrationError.missingStep`, `StorageMigrationError.storedVersionNewer`
  (an older app reading data from a newer one), or whatever the step threw.
- Key-value values migrate the same way, keyed by their value type.
- `metadata(_:id:)?.version` reports a record's stored version.

---

## Error handling

Every failure is a `LocalStorageError`:

| Case | When |
|---|---|
| `encodingFailed(underlying:)` | The value could not be encoded. Nothing was written. |
| `decodingFailed(key:underlying:)` | Stored bytes do not decode into the requested type (DTO change or corrupt record) |
| `migrationFailed(key:underlying:)` | An older record couldn't be upgraded to the type's current version (see [Migrating stored DTOs](#migrating-stored-dtos)) |
| `persistenceFailed(underlying:)` | The underlying store failed to read or write |
| `containerInitializationFailed(underlying:)` | The store could not be opened |
| `cancelled` | The calling task was cancelled before the operation started. Nothing was written. |

A missing or expired record is **not** an error; reads return `nil`.

```swift
do {
    let user = try await storage.fetch(User.self, id: id)
} catch let error as LocalStorageError {
    switch error.code {
    case .decodingFailed:
        try await storage.delete(User.self, id: id)     // stale shape: drop and refetch
    case .cancelled:
        break
    default:
        logger.error("storage failed: \(error)")
    }
}
```

`error.code` is a stable, `Equatable` discriminant you can use in `switch` statements and tests.

---

## Logging

Logging is off by default. Turn it on with a sink and a level:

```swift
let storage = try LocalStorage(configuration: .init(
    logger: OSLogStorageLogger(subsystem: "com.example.myapp", category: "storage"),
    logLevel: .info
))
```

| Level | Emits |
|---|---|
| `.none` | nothing (default) |
| `.error` | failed operations |
| `.info` | plus writes and deletes (operation, key, byte count) |
| `.debug` | plus reads |

Log lines never contain payloads or error descriptions, only the operation, the key, byte counts
and the error's type. To route lines elsewhere, conform to `StorageLogger`:

```swift
struct PrintLogger: StorageLogger {
    func log(_ line: String, level: StorageLogLevel) { print(line) }
}
```

---

## Testing and mocking

Use an in-memory store in unit tests and SwiftUI previews:

```swift
import Testing
import SwiftLocalStorage

@Test func cachesProfile() async throws {
    let storage = try LocalStorage(configuration: .inMemory)
    let sut = ProfileService(storage: storage)
    ...
}
```

For tests that need no SwiftData at all, or that need to seed raw bytes (for example a corrupt
record), use the test double behind the `SwiftLocalStorageTesting` SPI:

```swift
@_spi(SwiftLocalStorageTesting) import SwiftLocalStorage

// SwiftData-backed, in memory, with a controllable clock: test expiry without waiting.
let storage = try LocalStorage(configuration: .inMemory, now: { clock.now })

// No SwiftData at all; seed raw or old-version records directly.
let engine = InMemoryStorageEngine()
let double = LocalStorage(engine: engine, now: { fixedDate })
await engine.insertRaw(Data("{ bad".utf8), typeName: "User", id: "1")
await engine.insertRaw(oldPayload, typeName: "User", id: "2", version: 1)
```

SPI types are for tests. They are not covered by the semantic-versioning guarantee.

---

## Thread safety

- `LocalStorage`, `LocalRepository`, `LocalStorageConfiguration` and every public value type are
  `Sendable`.
- All SwiftData work runs on one `@ModelActor`, so there is no shared `ModelContext` and no data
  race. The test suite runs 100 concurrent saves, reads and mixed operations, and passes under
  ThreadSanitizer.
- The same behavioral contract suite runs against both the SwiftData engine and the in-memory test
  double, so tests written against the double hold for production. Library line coverage is about
  95%, and CI fails below 90%.
- Encoding and decoding run on the caller's task, outside the actor, so they don't queue behind
  other storage work.
- Batch saves are atomic: the whole batch is stored, or none of it is.

---

## Performance

What each call costs, so you can pick the right one for large types:

| Call | Work done |
|---|---|
| `fetch(_:id:)`, `exists`, `metadata` | one indexed lookup by key, one decode |
| `fetch(_:options:)`, `page(_:page:pageSize:)` | sort and slice in SQLite; decodes only the rows returned |
| `fetch(_:matching:orderedBy:options:)`, `count(_:matching:)`, `page(_:matching:…)` | filter, sort and slice in SQLite on index slots; decodes only the rows returned |
| `count(_:)` | a `COUNT` in SQLite; decodes nothing |
| `fetch(_:where:options:)` | decodes values in memory 500 at a time, stopping at `offset + limit` matches |
| `all(_:batchSize:)` | one `limit`/`offset` fetch per batch as the loop advances |
| `save([values])` | encodes on the caller's task, then one transaction |
| `updates(of:)`, `updates(of:matching:…)` | one refetch per burst of writes, not one per write |
| First indexed query of a type | re-indexes stale records once per declaration per `LocalStorage` instance |
| First read of an old-version record | runs its migration steps once and writes the result back |
| `migrateAll(_:)` | walks the type 500 records at a time, rewriting outdated ones |

Encoding and decoding run on the calling task, outside the storage actor, so a large decode
doesn't block other storage calls. Logging is off by default, and log lines are built only when
their level is enabled.

Measured on an Apple M1 Pro (release build, on-disk store, median of 5 runs):

| Operation | Time |
|---|---:|
| save 1,000 records (one batch) | 148 ms |
| fetch all of 1,000 | 33 ms |
| filter 1,000 by index (`matching:`) | 4.0 ms |
| filter 1,000 by prefix / any-of | 4.2 ms / 3.9 ms |
| filter 1,000 by closure (`where:`) | 37 ms |
| save / fetch a 10 MB payload | 56 ms / 19 ms |

Full table and notes in [docs/benchmarks.md](docs/benchmarks.md). Run them on your own machine with
`swift run -c release SwiftLocalStorageBenchmarks`.

---

## Using it with SwiftNetworkKit

A cache-first repository in a few lines:

```swift
import SwiftNetworkKit
import SwiftLocalStorage

struct UserRepository: Sendable {
    let client: NetworkClient
    let users: LocalRepository<User>

    func user(id: UUID) async throws -> User {
        if let cached = try await users.fetch(id: id) {
            return cached                                     // fresh cache hit
        }
        let user: User = try await client.request(GetUser(id: id))
        try await users.save(user, expiration: .minutes(15))
        return user
    }
}
```

Network-first, stale-while-revalidate and other policies follow the same shape. A generic cached
repository is a candidate for a future companion package; see the [roadmap](ROADMAP.md).

---

## Complete example

One feature, using most of the package: a versioned, indexed DTO cached from the network, a
migration for its previous shape, a live SwiftUI list, and maintenance at launch.

```swift
import SwiftLocalStorage
import SwiftUI

// MARK: Model

struct Article: Codable, Identifiable, Sendable {
    let id: Int
    var title: String
    var topic: String
    var publishedAt: Date
    var isRead: Bool            // added in version 2
}

extension Article: LocalStorageNaming, LocalStorageVersioned, LocalStorageIndexed {
    static var storageTypeName: String { "Article" }
    static var storageVersion: Int { 2 }
    static var storageIndexes: [StorageIndex<Article>] {
        [.string("topic") { $0.topic }, .number("publishedAt") { $0.publishedAt }, .number("isRead") { $0.isRead }]
    }
}

/// How version 1 was stored, before `isRead` existed.
private struct ArticleV1: Codable, Sendable {
    let id: Int
    var title: String
    var topic: String
    var publishedAt: Date
}

// MARK: Storage

enum AppStorage {
    static func open() throws -> LocalStorage {
        try LocalStorage(configuration: .init(
            name: "News",
            logger: OSLogStorageLogger(subsystem: "com.example.news"),
            logLevel: .error,
            migrations: [
                StorageMigration(Article.self, from: 1) { (old: ArticleV1) in
                    Article(id: old.id, title: old.title, topic: old.topic, publishedAt: old.publishedAt, isRead: false)
                },
            ]
        ))
    }

    /// Launch maintenance: upgrade old records up front and reclaim expired cache space.
    static func maintain(_ storage: LocalStorage) async {
        _ = try? await storage.migrateAll(Article.self)
        _ = try? await storage.removeExpired()
    }
}

// MARK: Repository

struct ArticleRepository: Sendable {
    let articles: LocalRepository<Article>
    let fetchRemote: @Sendable () async throws -> [Article]      // e.g. a SwiftNetworkKit call

    /// Serve the cache while it's fresh (expired records don't count); otherwise refresh it.
    func refreshIfNeeded() async throws {
        guard try await articles.count() == 0 else { return }
        try await articles.save(try await fetchRemote(), expiration: .minutes(30))
    }

    /// Unread articles in a topic, newest first, filtered and sorted in the store.
    func unread(topic: String) -> AsyncThrowingStream<[Article], any Error> {
        articles.updates(
            matching: [.equals("topic", topic), .equals("isRead", false)],
            orderedBy: .descending("publishedAt")
        )
    }

    func markRead(_ article: Article) async throws {
        var read = article
        read.isRead = true
        try await articles.save(read, expiration: .minutes(30))
    }
}

// MARK: UI

struct UnreadView: View {
    let repository: ArticleRepository
    let topic: String
    @State private var articles: [Article] = []

    var body: some View {
        List(articles) { article in
            Button(article.title) { Task { try? await repository.markRead(article) } }
        }
        .task {
            try? await repository.refreshIfNeeded()
            do {
                for try await unread in repository.unread(topic: topic) { articles = unread }
            } catch {
                // LocalStorageError: show an error state
            }
        }
    }
}
```

> [!NOTE]
> Keeping `isRead` inside a cached DTO is shown for brevity. For state the user owns, a separate
> non-expiring type is usually better, so a cache expiry can't drop it.

---

## Demo app

[`Examples/SwiftLocalStorageDemo`](Examples/SwiftLocalStorageDemo) is a complete SwiftUI iOS app
built with Clean Architecture + MVVM:

| Tab | Shows |
|---|---|
| **Catalog** | cache-first loading with a live expiry countdown, paging, and a category filter and price sort on indexed fields |
| **Notes** | a CRUD repository rendered from a live indexed query, with prefix search (`hasPrefix`) and a priority filter (`oneOf`) running in the store; `Note` is on version 2 with a migration |
| **Settings** | key-value storage for preferences and launch bookkeeping |
| **Inspector** | a live change feed, the latest notes from `@StoredQuery`, record counts, `removeExpired()`, delete-all and the storage log, with a switch kept by `@StoredValue` |

The Domain layer never imports the package, and the demo's tests run its real repositories and
view models on an in-memory store with an injected clock.

```bash
open Examples/SwiftLocalStorageDemo/SwiftLocalStorageDemo.xcodeproj
```

---

## Best practices

- Create one `LocalStorage` per store and inject it. Don't open a new one per call.
- Adopt `LocalStorageNaming` on every type you persist before your first release.
- Keep persisted DTOs backward-compatible. Prefer optional additions.
- Use expirations for anything that came from the network, and `.never` for user-created data.
- Call `removeExpired()` occasionally, for example on launch or on background, if you cache a lot
  of data.
- Use `.inMemory` in tests and previews.
- Never store secrets here. Use the Keychain.

---

## Known limitations

- **Closure filters run in memory.** `fetch(_:where:)` decodes values 500 at a time until it has
  enough matches. Use [indexed fields](#indexed-fields) for filters and sorts that must scale.
  Indexed queries support AND only (plus `oneOf` within one string index), with up to three
  indexes per type; string matching is case-sensitive.
- **Change events are per instance.** Only writes made through the same `LocalStorage` instance are
  observed. Share one instance per store.
- **Live queries refetch on every write to their type.** `updates` refetches once per burst of
  writes, even when the write doesn't affect the result.
- **Migrations go forward only.** An older app build reading a newer record gets `migrationFailed`
  with `storedVersionNewer`.
- **Apple platforms only**, because SwiftData is Apple-only.
- **No encryption at rest** beyond the platform's data protection.

---

## FAQ

**Why not just use SwiftData directly?**
Do that if you're happy modeling your data as `@Model` classes. SwiftLocalStorage is for apps whose
model is already a set of `Codable` DTOs and who want caching semantics (expiration, metadata)
without a parallel entity layer.

**Why not `UserDefaults` or files?**
`UserDefaults` is meant for small preferences, and hand-rolled file caches need their own
indexing, expiry and concurrency control. SwiftLocalStorage gives you both entity and key-value
storage behind one API, with transactions and concurrency safety.

**Why does `fetch` return an optional instead of throwing `notFound`?**
For a cache, a miss is normal control flow. Errors are reserved for things that actually went
wrong.

**Can I use my own storage engine?**
Not yet. The engine protocol stays internal in 1.x.

**What happens to data already on devices when I update the package?**
It's kept. The store schema upgrades itself when the store opens: stores from 0.1–0.2.2 (V1),
0.2.3–0.5 (V2) and 0.6–1.1 (V3) move to the current V4 in place. Records written before indexes existed are
re-indexed on the first indexed query. Your *DTO* changes are yours to migrate, see
[Migrating stored DTOs](#migrating-stored-dtos).

**Does it work with SwiftUI?**
Yes. `updates(of:)` is a live query built for `.task { for try await ... }`, and `changes(of:)`
gives typed events for view models. See [Observation and SwiftUI](#observation-and-swiftui).

---

## Communication

| If you want to | Then |
|---|---|
| Ask how to do something, or discuss an idea | Open a thread in [GitHub Discussions](https://github.com/ihusnainalii/SwiftLocalStorage/discussions) |
| Report a bug | Open a [GitHub issue](https://github.com/ihusnainalii/SwiftLocalStorage/issues) with your OS/Xcode versions and a minimal reproduction |
| Request a feature | Start a Discussion first, then open an issue if there is agreement |
| Report a security vulnerability | Do **not** open a public issue. Follow [SECURITY.md](SECURITY.md) |
| Contribute code | Read [CONTRIBUTING.md](CONTRIBUTING.md) first |

---

## Upgrading

Stored data carries over across every release. Only these releases need code changes:

| From → to | What to change |
|---|---|
| 1.4 → 1.5 | Nothing required. |
| 1.3 → 1.4 | Nothing required. Apps with the iCloud entitlement should update: SwiftData could refuse to open the store. |
| 1.2 → 1.3 | Nothing required. To sync through iCloud, add the `SwiftLocalStorageCloudKit` product (preview). |
| 1.1 → 1.2 | Nothing required. Stores upgrade to schema V4 automatically (three empty sync tables). Sync is opt-in and a preview. |
| 1.0 → 1.1 | Nothing required. Two different `equals` on one index now match nothing instead of failing a precondition. |
| 0.6 → 1.0 | Nothing required. 1.0 freezes the 0.6 API; batch saves are faster. |
| any → 0.6 | Nothing required. To use indexed fields, adopt `LocalStorageIndexed`; existing records are indexed automatically. |
| ≤ 0.4 → 0.5 | `LocalStorageError` gained `migrationFailed(key:underlying:)` (and `Code.migrationFailed`). Add a case to exhaustive `switch` statements. |
| ≤ 0.2 → 0.3+ | Nothing required. New parameters all have defaults. |

See [CHANGELOG.md](CHANGELOG.md) for every change by version.

---

## Versioning

[Semantic Versioning](https://semver.org). Since 1.0.0 the API is stable: **major** for breaking
changes, **minor** for additions, **patch** for fixes. Code that compiles against 1.x keeps
compiling against every later 1.x, and a store written by 1.x opens in every later 1.x. CI runs
`swift package diagnose-api-breaking-changes` against the latest release on every pull request.

Two things are allowed in a minor release: new cases in the error enums (`LocalStorageError`,
`LocalStorageError.Code`, `StorageMigrationError`), so handle errors with a `default` branch, and
higher minimum platforms. Types behind `@_spi(SwiftLocalStorageTesting)` and the internal storage
engine are never covered. Details: the *API Stability* article in the DocC catalog.

Every release is tagged `vX.Y.Z`, has a GitHub Release, and has a section in
[CHANGELOG.md](CHANGELOG.md). Commits follow [Conventional Commits](https://www.conventionalcommits.org).

---

## Roadmap

See [ROADMAP.md](ROADMAP.md). Queries shipped in 0.3, observation in 0.4, DTO migrations in 0.5,
indexed fields in 0.6, and the 1.0 API freeze with a DocC catalog and benchmarks.

---

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). In short: zero dependencies, Swift 6 strict concurrency,
Conventional Commits, a `CHANGELOG.md` entry with every change, and green checks:

```bash
swift build --build-tests -Xswiftc -warnings-as-errors
swift test --parallel
swift test --sanitize=thread
bash scripts/coverage.sh          # line coverage floor: 90%
```

---

## Security policy

See [SECURITY.md](SECURITY.md) for supported versions and how to privately report a
vulnerability.

---

## License

SwiftLocalStorage is released under the [Apache License 2.0](LICENSE).

---

## Author

**Husnain Ali** ([GitHub @ihusnainalii](https://github.com/ihusnainalii))
