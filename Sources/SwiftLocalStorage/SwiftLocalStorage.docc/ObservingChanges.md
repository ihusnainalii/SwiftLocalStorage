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

Both streams end when the consuming task is cancelled.
