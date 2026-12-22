# SwiftLocalStorage 1.4: `@StoredQuery` and Store Location: Design Spec

**Status:** Approved · **Date:** 2026-12-22 · **Target:** `v1.4.0` · **Branch:** `feat/1.4.0`

## 1. Goal

Two additions to the stable API, with no breaking changes:

1. A SwiftUI property wrapper over the existing live queries, so views don't manage a stream by hand.
2. A way to choose where the store lives, so an app can share it with its widgets and extensions.

## 2. Decisions

| Question | Decision |
|---|---|
| Packaging | Both go in the core `SwiftLocalStorage` product. SwiftUI is a system framework on every supported platform, so there are still zero third-party dependencies. |
| Query engine | None added. `@StoredQuery` consumes `updates(of:options:)` and `updates(of:matching:orderedBy:options:)`. |
| Finding the storage | The SwiftUI environment, set once with `.localStorage(_:)`. |
| Location API | A `location` property on `LocalStorageConfiguration`. A new `init` parameter would remove the current initializer and break the 1.x promise. |
| Default location | `.automatic`, which is what 1.3 does. Existing stores stay where they are. |
| SwiftData's own CloudKit mirroring | Always off (`cloudKitDatabase: .none`). Its default turns on with the iCloud entitlement and rejects the store's unique keys. |
| Processes | One writer (the app), any number of readers (widgets, extensions). |

## 3. Public API

```swift
extension View {
    /// Makes `storage` available to every ``StoredQuery`` below this view.
    public func localStorage(_ storage: LocalStorage) -> some View
}

@propertyWrapper @MainActor
public struct StoredQuery<Value: Identifiable & Codable & Sendable>: DynamicProperty {
    public init(_ type: Value.Type, options: FetchOptions = .default)
    public init(
        _ type: Value.Type, matching filters: [StorageFilter],
        orderedBy order: StorageIndexOrder? = nil, options: FetchOptions = .default
    ) where Value: LocalStorageIndexed

    public var wrappedValue: [Value] { get }
    public var projectedValue: Status { get }

    public struct Status {
        /// `true` until the first result or error arrives.
        public var isLoading: Bool { get }
        /// The failure that ended the query, if any. The last values are kept.
        public var error: (any Error)? { get }
    }
}

public enum StorageLocation: Sendable, Hashable {
    /// SwiftData's default location. With the App Groups entitlement, that is the group container.
    case automatic
    /// The container of this app group.
    case appGroup(String)
    /// `<name>.store` inside this folder, which is created if needed.
    case directory(URL)
}

extension LocalStorageConfiguration {
    public var location: StorageLocation   // default .automatic
}
```

## 4. `@StoredQuery` behaviour

- The view holds a main-actor observable loader in `@State`. `update()` gives it the storage and
  the query; it does nothing when neither has changed.
- When the filters, order, options or storage change, the old stream is cancelled and a new one
  starts. Previous values stay visible until the new result arrives, so lists don't flash empty.
  A late result from a cancelled stream is dropped.
- The stream's task holds the loader weakly and is cancelled when the loader goes away.
- `update()` must not change observed state, because it runs during a view update. State changes
  happen in the task.
- An error ends the query, as it ends `updates` today: `error` is set and the last values stay.
  It starts again when the query changes or the view is re-created.
- No storage in the environment: `assertionFailure` in debug builds. In release the result is empty
  and `isLoading` stays `true`.

## 5. Store location behaviour

- `isStoredInMemoryOnly` wins over `location`.
- `.appGroup` looks up the container with `containerURL(forSecurityApplicationGroupIdentifier:)`
  before opening. If it is `nil`, opening throws `containerInitializationFailed`. macOS returns a
  path even without the entitlement, so there the failure may come from opening the store instead.
- `.directory` creates the folder. A URL that isn't a file URL throws the same error.

### Limits to document

- **One writing process.** The insertion counter and sync revision are cached in memory, so two
  writing processes could hand out the same numbers.
- **Reads may write a little.** Purging expired records and saving migrated records happen during
  reads. Neither uses the insertion counter. The plan includes a test for this from a second instance.
- **No change events between instances or processes.** Reload widgets with WidgetKit.
- **Changing the location opens a new, empty store.** Existing data is not moved.

## 6. Testing

- **Loader:** first result, later writes, filtered query, query change, storage change, error keeps
  values, late result dropped, cancellation on release.
- **Location:** `.directory` creates a nested folder and reopens its data; two names in one folder
  stay separate; non-file URL throws; in-memory ignores the location; `.automatic` resolves to the
  same file as 1.3.
- **Second reader:** a second `LocalStorage` on the same folder sees inserts, updates and deletes
  made by the first. A SwiftData probe already confirmed this for inserts and updates.
- **Demo:** one screen moves to `@StoredQuery`, checked in the simulator.
- **Not covered:** a real widget with a signed app group. It needs a developer team, so it becomes a
  manual checklist.
- **Gate:** warnings as errors, both sanitizers, coverage floor, all five platforms, DocC, and
  `diagnose-api-breaking-changes` against the latest release.

## 7. Out of scope

Observable key-value entries, moving a store between locations, several writing processes, and
cross-process change events.
