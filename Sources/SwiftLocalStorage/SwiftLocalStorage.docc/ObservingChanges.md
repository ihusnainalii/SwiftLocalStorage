# Observing Changes

React to writes with a SwiftUI property wrapper, a typed change feed or a live query.

## In a SwiftUI view

``StoredQuery`` keeps a view in sync with the store. Set the storage once, near the root, with
`localStorage(_:)`:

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

The projected value (`$users`) reports loading and errors. When the options or filters change, the
query restarts and the previous values stay until the new ones arrive.

``StoredValue`` does the same for one key-value entry, and saves what the view changes:

```swift
struct SettingsView: View {
    @StoredValue("settings") private var settings = AppSettings()

    var body: some View {
        Toggle("Dark mode", isOn: $settings.darkMode)
            .disabled(!_settings.status.isEditable)
    }
}
```

Here the projected value (`$settings`) is a binding, so loading and errors are in
``StoredValue/status``. Changes made before the entry has loaded are ignored, so a default can't
replace stored data. Disable controls until ``StoredValue/Status/isEditable`` is `true`.

## Change feed

``LocalStorage/changes(of:)`` yields a ``StorageChange`` for every write to a type made through
this storage instance:

```swift
for await change in storage.changes(of: User.self) {
    switch change {
    case .inserted(let user), .updated(let user): show(user)
    case .deleted(let user): hide(user)
    case .cleared, .expired: reload()
    }
}
```

## Live query

``LocalStorage/updates(of:options:)`` yields the current results immediately, then again after
each burst of writes, coalesced into a single refetch:

```swift
.task {
    do {
        for try await users in storage.updates(of: User.self, options: FetchOptions(sort: .newestFirst)) {
            self.users = users
        }
    } catch {
        self.error = error
    }
}
```

For indexed types, ``LocalStorage/updates(of:matching:orderedBy:options:)`` is the same live query
with an in-store filter (see <doc:IndexedFields>).

## Key-value entries

``LocalStorage/updates(of:forKey:)`` follows one key. It yields the stored value immediately and
after every change, and `nil` when nothing is stored:

```swift
for try await settings in storage.updates(of: AppSettings.self, forKey: "settings") {
    apply(settings)
}
```

Every stream ends when the consuming task is cancelled.
