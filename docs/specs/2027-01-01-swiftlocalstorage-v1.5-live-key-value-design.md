# SwiftLocalStorage 1.5: Live Key-Value Entries: Design Spec

**Status:** Awaiting review · **Date:** 2027-01-01 · **Target:** `v1.5.0` · **Branch:** `feat/1.5.0`

## 1. Goal

Key-value entries can be stored but not observed, which the README lists as a known limitation.
1.5 adds, with no breaking changes:

1. A stream that follows one key.
2. `@StoredValue`, a SwiftUI property wrapper that reads, follows and writes one key. It works like
   `@AppStorage`, for any `Codable` type.

## 2. Decisions

| Question | Decision |
|---|---|
| Packaging | The core `SwiftLocalStorage` product, next to `@StoredQuery`. |
| Finding the storage | The same `.localStorage(_:)` environment value as `@StoredQuery`. |
| `$value` | A `Binding`, as with `@AppStorage`, so controls can use it directly. |
| Loading and errors | `_value.status`, because `$value` is the binding. |
| Writing | The view changes at once and the save follows in the background. |
| Writing before the first load | Ignored. Saving then could replace stored data with defaults. |
| Optional values | `nil` removes the entry. |
| Store format | Unchanged. Schema V4 stays. |

## 3. Public API

```swift
extension LocalStorage {
    /// The value under `key` now, then again after every change to it. `nil` when nothing is stored.
    public func updates<V: Codable & Sendable>(
        of type: V.Type, forKey key: String
    ) -> AsyncThrowingStream<V?, any Error>
}

@propertyWrapper @MainActor
public struct StoredValue<Value: Codable & Sendable>: DynamicProperty {
    public init(wrappedValue: Value, _ key: String)
    /// For `var lastSync: Date?` with no default.
    public init<Wrapped: Codable & Sendable>(_ key: String) where Value == Wrapped?

    public var wrappedValue: Value { get nonmutating set }
    public var projectedValue: Binding<Value> { get }
    public var status: Status { get }

    public struct Status {
        /// `true` until the first load succeeds or fails.
        public let isLoading: Bool
        /// `true` when changes are saved: the latest load succeeded.
        public let isEditable: Bool
        /// The latest failure to load or save, if any.
        public let error: (any Error)?
    }
}
```

```swift
struct SettingsView: View {
    @StoredValue("settings") private var settings = AppSettings()
    @StoredValue("lastSync") private var lastSync: Date?

    var body: some View {
        Form {
            Toggle("Dark mode", isOn: $settings.darkMode)
            Button("Forget last sync") { lastSync = nil }
        }
        .disabled(!_settings.status.isEditable)
    }
}
```

`isEditable` is separate from `isLoading` because after a failed load the value is no longer
loading, but it still must not be saved.

## 4. Stream behaviour

- `set(_:forKey:)` and `remove(forKey:)` notify observers of that key after the write commits. The
  stream then reads the key again. `removeAll()` and `removeExpired()` notify every observer, as today.
- It subscribes before the first read, so no change can be missed between the two.
- Bursts are coalesced, and a slow consumer gets the newest value. This is the same as `updates(of:)`.
- A failed read ends the stream with the error.
- An entry that expires is not announced at that moment. The next read or `removeExpired()` shows it
  as `nil`.
- Events stay inside one `LocalStorage` instance. Writes from a widget or another process are not
  announced.

## 5. `@StoredValue` behaviour

### Reading
- With nothing stored it shows the default. The default is never saved by itself.
- If an entry is removed or found expired, the value goes back to the default.
- When the key or storage changes, the new entry is loaded. The old value stays visible until then,
  and changes are ignored in between.
- After a failed load the last value stays and changes are ignored until a load succeeds. The data
  that could not be read is left alone. Calling `set(_:forKey:)` directly still replaces it.
- No storage in the environment: `assertionFailure` in debug builds. In release the default is shown,
  `isLoading` stays `true` and changes are ignored.

### Writing
- One save runs at a time. Changes made during a save are combined, and only the newest is saved next.
- The stream is closed while saves are running and reopened after the last one. An older stored value
  therefore can't replace a newer one on screen, and reopening reads the key again, so a change made
  elsewhere in the meantime is picked up.
- After a failed save, the reopened stream brings back the stored value. `error` stays set until a
  later save succeeds.
- A change is saved even if the view disappears. If the key or storage changes first, pending changes
  go to the old key in the old storage.
- Ignored changes are logged at `.error`, with the key and never the value.

### Optional values
- Setting `nil` removes the entry. With a non-`nil` default, the default then shows again.
- `Value?` is stored exactly as `Value`, with the same type name and version, so
  `set(_:forKey:)`, `get(_:forKey:)` and migrations work on the same entry.
- Optionals are recognised at run time. A compiler probe with Swift 6.4 showed that
  `@StoredValue("k") var x: Date? = nil` picks the general initializer even when an optional
  overload exists, which would have saved a null.

### Limits to document
- A save can be lost if the app is killed right after a change. Use `try await storage.set` for
  values that must be saved before continuing.
- Two views editing the same key: the last save wins for the whole value, not per field.
- Values are not encrypted. Secrets belong in the Keychain.

## 6. Testing

- **Stream:** first value, `nil` when missing, set, remove, `removeAll`, `removeExpired`, other keys
  don't trigger it, failed read ends it, cancellation unsubscribes. Run on both engines.
- **Loading:** default shown and not saved, stored value loaded, key change, storage change.
- **Data safety:** a change before the first load leaves the stored value intact; so does a change
  after a failed load.
- **Saving:** rapid changes end on the last value, on screen and in the store; no older value appears
  on screen; a failed save restores the stored value and sets `error`; the next good save clears it;
  a change is saved after the loader is released; a pending change goes to the old key.
- **Two observers** of one key stay in sync.
- **Optionals:** all three declarations (no default, `= nil`, a default); `nil` removes; a versioned
  type still migrates.
- **Demo:** the Inspector gets a "Show storage log" switch on `@StoredValue`, checked in the simulator,
  including after "Delete all data". The Settings tab keeps its repository, which shows the
  clean-architecture route.
- **Gate:** warnings as errors, both sanitizers, coverage floor, all five platforms, DocC, and
  `diagnose-api-breaking-changes` against v1.4.0. CI also compiles it with Swift 6.1.

## 7. Documentation

README (key-value section, `@StoredValue`, known limitations, API tables), DocC (ObservingChanges,
GettingStarted and the symbol index), CHANGELOG, ROADMAP and the demo README. The website follows
after the release.

## 8. Out of scope

Making sync stable, syncing key-value entries, encryption at rest, more sync providers, events
across processes, and per-field merging.
