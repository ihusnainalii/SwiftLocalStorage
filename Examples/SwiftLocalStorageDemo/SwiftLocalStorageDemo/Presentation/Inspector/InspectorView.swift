import SwiftLocalStorage
import SwiftUI

/// Looks inside the store: record counts, maintenance actions and the live storage log.
struct InspectorView: View {
    @Bindable var viewModel: InspectorViewModel
    @State private var confirmDeleteAll = false

    var body: some View {
        NavigationStack {
            List {
                Section("Records") {
                    LabeledContent("Products (live)", value: "\(viewModel.stats.liveProducts)")
                    LabeledContent("Notes", value: "\(viewModel.stats.notes)")
                }

                LatestNotesSection()

                Section {
                    Button("Remove expired records", systemImage: "clock.badge.xmark") {
                        Task { await viewModel.removeExpired() }
                    }
                    Button("Delete all data", systemImage: "trash", role: .destructive) {
                        confirmDeleteAll = true
                    }
                } header: {
                    Text("Maintenance")
                } footer: {
                    if let message = viewModel.statusMessage { Text(message) }
                }

                Section {
                    if viewModel.activity.isEmpty {
                        Text("Save, edit or delete something in another tab.").foregroundStyle(.secondary)
                    }
                    ForEach(viewModel.activity.prefix(10)) { ActivityRow(event: $0) }
                } header: {
                    Text("Live changes")
                } footer: {
                    Text("From changes(of:), delivered after each write commits.")
                }

                StorageLogSection(logFeed: viewModel.logFeed)
            }
            .navigationTitle("Inspector")
            .refreshable { await viewModel.refresh() }
            .task { await viewModel.refresh() }
            .confirmationDialog("Delete every record in the store?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                Button("Delete all data", role: .destructive) { Task { await viewModel.deleteAll() } }
            }
            .errorAlert($viewModel.errorMessage)
        }
    }
}

/// Reads the store straight from the view: no view model, no stream to manage.
private struct LatestNotesSection: View {
    @StoredQuery(Note.self, options: FetchOptions(sort: .newestFirst, limit: 3)) private var notes

    var body: some View {
        Section {
            if $notes.isLoading {
                ProgressView()
            } else if notes.isEmpty {
                Text("No notes yet.").foregroundStyle(.secondary)
            }
            ForEach(notes) { Text($0.title) }
        } header: {
            Text("Latest notes")
        } footer: {
            Text("From @StoredQuery, updated after every write.")
        }
    }
}

/// A switch kept in the store with `@StoredValue`, and the log it shows or hides.
private struct StorageLogSection: View {
    let logFeed: StorageLogFeed
    @StoredValue("inspector.showsLog") private var showsLog = true

    var body: some View {
        Section {
            Toggle("Show storage log", isOn: $showsLog)
                .disabled(!_showsLog.status.isEditable)
            if showsLog {
                if logFeed.entries.isEmpty {
                    Text("No log lines yet.").foregroundStyle(.secondary)
                }
                ForEach(logFeed.entries) { LogRow(entry: $0) }
            }
        } header: {
            HStack {
                Text("Storage log")
                Spacer()
                Button("Clear") { logFeed.clear() }.font(.caption)
            }
        } footer: {
            Text("Operation, key and byte count only. Payloads are never logged. The switch is a @StoredValue.")
        }
    }
}

private struct ActivityRow: View {
    let event: StorageActivity

    var body: some View {
        HStack {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 24)
            VStack(alignment: .leading) {
                Text("\(event.entity) \(event.kind.rawValue)").font(.subheadline.bold())
                if let detail = event.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(event.date, format: .dateTime.hour().minute().second())
                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch event.kind {
        case .inserted: "plus.circle.fill"
        case .updated: "pencil.circle.fill"
        case .deleted: "minus.circle.fill"
        case .cleared: "trash.circle.fill"
        case .expired: "clock.badge.xmark"
        }
    }

    private var color: Color {
        switch event.kind {
        case .inserted: .green
        case .updated: .blue
        case .deleted, .cleared: .red
        case .expired: .orange
        }
    }
}

private struct LogRow: View {
    let entry: StorageLogFeed.Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(entry.level.rawValue).font(.caption2.bold()).foregroundStyle(color)
                Text(entry.date, format: .dateTime.hour().minute().second())
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(entry.message).font(.caption.monospaced()).lineLimit(3)
        }
    }

    private var color: Color {
        switch entry.level {
        case .error: .red
        case .info: .blue
        case .debug: .secondary
        }
    }
}

#Preview {
    let container = AppContainer.preview()
    InspectorView(viewModel: container.inspector).localStorage(container.storage)
}
