#if canImport(SwiftUI)
import SwiftUI

/// A key-value entry in a SwiftUI view: read, kept up to date, and saved when the view changes it.
/// Like `@AppStorage`, for any `Codable` type.
///
/// ```swift
/// ContentView().localStorage(storage)  // once, near the root
///
/// struct SettingsView: View {
///     @StoredValue("settings") private var settings = AppSettings()
///
///     var body: some View {
///         Toggle("Dark mode", isOn: $settings.darkMode)
///             .disabled(!_settings.status.isEditable)
///     }
/// }
/// ```
///
/// The default shows while nothing is stored, and isn't saved by itself. A change shows at once and
/// is saved in the background, without an expiration. Setting an optional value to `nil` removes
/// the entry.
///
/// Changes made before the value has loaded are ignored, because saving them could replace stored
/// data with the default. Disable controls until ``Status/isEditable`` is `true`.
///
/// A change can be lost if the app is killed right after it. Await
/// ``LocalStorage/set(_:forKey:expiration:)`` for a value that must be saved before you continue.
@MainActor @propertyWrapper
public struct StoredValue<Value: Codable & Sendable>: DynamicProperty {
    /// How the value is doing, from `_settings.status`.
    public struct Status {
        /// `true` until the first load succeeds or fails.
        public let isLoading: Bool
        /// `true` when changes are saved: the latest load succeeded.
        public let isEditable: Bool
        /// The latest failure to load or save, if any. After a failed save the stored value is shown.
        public let error: (any Error)?
    }

    @Environment(\.localStorage) private var storage
    @State private var loader: StoredValueLoader<Value>
    private let key: String

    /// The value stored under `key`, or `wrappedValue` while nothing is stored.
    public init(wrappedValue: Value, _ key: String) {
        _loader = State(initialValue: StoredValueLoader(default: wrappedValue))
        self.key = key
    }

    /// The value stored under `key`, or `nil` while nothing is stored.
    public init<Wrapped: Codable & Sendable>(_ key: String) where Value == Wrapped? {
        self.init(wrappedValue: nil, key)
    }

    public var wrappedValue: Value {
        get { loader.value }
        nonmutating set { loader.set(newValue) }
    }

    public var projectedValue: Binding<Value> {
        let loader = loader
        return Binding(get: { loader.value }, set: { loader.set($0) })
    }

    /// Whether the value has loaded, can be changed, or has failed.
    public var status: Status {
        Status(isLoading: loader.isLoading, isEditable: loader.isEditable, error: loader.error)
    }

    nonisolated public mutating func update() {
        // SwiftUI calls this on the main thread, before every `body`.
        MainActor.assumeIsolated { [self] in
            guard let storage else {
                assertionFailure("@StoredValue needs a storage: add .localStorage(_:) to a parent view")
                return
            }
            loader.follow(key, in: storage)
        }
    }
}

/// Loads, follows and saves one key-value entry for a ``StoredValue``.
///
/// It either follows the entry or saves changes, never both, so a stored value that is older than
/// the one on screen can't replace it.
@MainActor @Observable
final class StoredValueLoader<Value: Codable & Sendable> {
    struct Access: Sendable {
        var updates: @Sendable () -> AsyncThrowingStream<Value?, any Error>
        var save: @Sendable (Value) async throws -> Void
    }

    /// The newest unsaved change to one entry. It outlives a change of key, to finish saving.
    private final class SaveQueue {
        var next: Value?
        init(_ value: Value) { next = value }
    }

    private(set) var value: Value
    private(set) var isLoading = true
    private(set) var isEditable = false
    var error: (any Error)? { saveError ?? loadError }

    private var loadError: (any Error)?
    private var saveError: (any Error)?

    private let defaultValue: Value
    @ObservationIgnored private var key: String?
    @ObservationIgnored private var storage: LocalStorage?
    @ObservationIgnored private var access: Access?
    /// `isEditable` without observation, so a view update can turn it off.
    @ObservationIgnored private var canSave = false
    @ObservationIgnored private var queue: SaveQueue?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(default value: Value) {
        self.value = value
        defaultValue = value
    }

    deinit { task?.cancel() }

    /// Starts following `key`, replacing the current one. Does nothing if neither the key nor the
    /// storage changed. Called during view updates, so observed state only changes in the task.
    func follow(_ key: String, in storage: LocalStorage, access: Access? = nil) {
        guard key != self.key || storage !== self.storage else { return }
        (self.key, self.storage) = (key, storage)
        self.access = access ?? Access(storage: storage, key: key)
        (canSave, queue) = (false, nil)
        listen()
    }

    /// Shows `newValue` and saves it. Ignored unless the latest load succeeded.
    func set(_ newValue: Value) {
        guard canSave, let access else {
            storage?.log(.error, "change to \(StorageKey.keyValue(key ?? "")) ignored: its value isn't loaded")
            return
        }
        value = newValue
        if let queue {
            queue.next = .some(newValue)
            return
        }
        task?.cancel()
        let queue = SaveQueue(newValue)
        self.queue = queue
        // Holds the loader until the last change is saved, even if the view is gone.
        Task {
            var failure: (any Error)?
            while let next = queue.next {
                queue.next = nil
                do {
                    try await access.save(next)
                    failure = nil
                } catch {
                    failure = error
                }
            }
            guard self.queue === queue else { return }
            self.queue = nil
            saveError = failure
            listen()
        }
    }

    private func listen() {
        guard let access else { return }
        task?.cancel()
        let updates = access.updates()
        task = Task { [weak self, canSave] in
            if !canSave { self?.isEditable = false }
            do {
                for try await stored in updates {
                    // A replaced stream may still deliver a buffered result.
                    guard let self, !Task.isCancelled else { return }
                    loaded(stored)
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                (self.canSave, isEditable, isLoading, loadError) = (false, false, false, error)
            }
        }
    }

    private func loaded(_ stored: Value?) {
        value = stored ?? defaultValue
        (canSave, isEditable, isLoading, loadError) = (true, true, false, nil)
    }
}

extension StoredValueLoader.Access {
    init(storage: LocalStorage, key: String) {
        let recordKey = StorageKey.keyValue(key)
        // `V?` is stored exactly as `V`, so the key-value calls and migrations see the same entry.
        // Checked at run time: an initializer for optionals isn't chosen for `var x: V? = nil`.
        let type: Any.Type = (Value.self as? any AnyOptional.Type)?.wrappedType ?? Value.self
        updates = {
            storage.live(recordKey) { try await storage.value(Value.self, storedAs: type, key: recordKey) }
        }
        save = { value in
            if let optional = value as? any AnyOptional, optional.isNil {
                try await storage.remove(forKey: key)
            } else {
                try await storage.set(value, storedAs: type, forKey: key, expiration: .never)
            }
        }
    }
}

private protocol AnyOptional {
    static var wrappedType: Any.Type { get }
    var isNil: Bool { get }
}

extension Optional: AnyOptional {
    fileprivate static var wrappedType: Any.Type { Wrapped.self }
    fileprivate var isNil: Bool { self == nil }
}
#endif
