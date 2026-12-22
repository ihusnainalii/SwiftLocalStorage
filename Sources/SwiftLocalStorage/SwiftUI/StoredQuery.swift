#if canImport(SwiftUI)
import SwiftUI

/// A live query in a SwiftUI view: the stored values of a type, kept up to date as they change.
///
/// ```swift
/// ContentView().localStorage(storage)  // once, near the root
///
/// struct NotesView: View {
///     @StoredQuery(Note.self, options: .init(sort: .newestFirst)) private var notes
///
///     var body: some View {
///         List(notes) { Text($0.title) }
///             .overlay { if $notes.isLoading { ProgressView() } }
///     }
/// }
/// ```
///
/// It follows the same changes as ``LocalStorage/updates(of:options:)``: writes made through the
/// storage in the environment.
@MainActor @propertyWrapper
public struct StoredQuery<Value: Identifiable & Codable & Sendable>: DynamicProperty {
    /// How the query is doing, from the projected value (`$notes`).
    public struct Status {
        /// `true` until the first result or error arrives.
        public let isLoading: Bool
        /// The failure that ended the query, if any. The last values stay available.
        public let error: (any Error)?
    }

    @Environment(\.localStorage) private var storage
    @State private var loader = StoredQueryLoader<Value>()
    private let query: StoredQueryLoader<Value>.Query
    private let open: StoredQueryLoader<Value>.Open

    /// All values of `type`, sorted and sliced by `options`.
    public init(_ type: Value.Type, options: FetchOptions = .default) {
        query = .init(options: options)
        open = { $0.updates(of: type, options: options) }
    }

    /// The values of `type` matching every condition in `filters`, filtered and ordered in the store.
    public init(
        _ type: Value.Type, matching filters: [StorageFilter], orderedBy order: StorageIndexOrder? = nil,
        options: FetchOptions = .default
    ) where Value: LocalStorageIndexed {
        query = .init(filters: filters, order: order, options: options)
        open = { $0.updates(of: type, matching: filters, orderedBy: order, options: options) }
    }

    public var wrappedValue: [Value] { loader.values }

    public var projectedValue: Status { Status(isLoading: loader.isLoading, error: loader.error) }

    nonisolated public mutating func update() {
        // SwiftUI calls this on the main thread, before every `body`.
        MainActor.assumeIsolated { [self] in
            guard let storage else {
                assertionFailure("@StoredQuery needs a storage: add .localStorage(_:) to a parent view")
                return
            }
            loader.follow(query, in: storage, open: open)
        }
    }
}

extension View {
    /// Makes `storage` available to every ``StoredQuery`` in this view.
    public func localStorage(_ storage: LocalStorage) -> some View {
        environment(\.localStorage, storage)
    }
}

extension EnvironmentValues {
    private struct LocalStorageKey: EnvironmentKey {
        static let defaultValue: LocalStorage? = nil
    }

    var localStorage: LocalStorage? {
        get { self[LocalStorageKey.self] }
        set { self[LocalStorageKey.self] = newValue }
    }
}

/// Runs one live query at a time for a ``StoredQuery`` and holds its latest result.
@MainActor @Observable
final class StoredQueryLoader<Value: Identifiable & Codable & Sendable> {
    struct Query: Hashable, Sendable {
        var filters: [StorageFilter] = []
        var order: StorageIndexOrder?
        var options = FetchOptions.default
    }

    typealias Open = @Sendable (LocalStorage) -> AsyncThrowingStream<[Value], any Error>

    private(set) var values: [Value] = []
    private(set) var isLoading = true
    private(set) var error: (any Error)?

    @ObservationIgnored private var query: Query?
    @ObservationIgnored private var storage: LocalStorage?
    @ObservationIgnored private var task: Task<Void, Never>?

    deinit { task?.cancel() }

    /// Starts following `query`, replacing the current one. Does nothing if neither the query nor
    /// the storage changed. Called during view updates, so observed state only changes in the task.
    func follow(_ query: Query, in storage: LocalStorage, open: Open) {
        guard query != self.query || storage !== self.storage else { return }
        (self.query, self.storage) = (query, storage)
        task?.cancel()
        let results = open(storage)
        task = Task { [weak self] in
            do {
                for try await values in results {
                    // A replaced query may still deliver a buffered result.
                    guard let self, !Task.isCancelled else { return }
                    (self.values, self.isLoading, self.error) = (values, false, nil)
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                (self.isLoading, self.error) = (false, error)
            }
        }
    }
}
#endif
