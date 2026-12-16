import SwiftUI
import ClipboardCore

/// The main screen: shared clipboard history, newest first.
///
/// Fetches when the screen opens, when the app returns to the
/// foreground (so a clip pushed from the Share Extension or another
/// device is just there), on pull-to-refresh, and from the Refresh
/// button — never on a timer. Tapping an entry opens its detail
/// view; selection alone never touches the clipboard. Push is the
/// `UIPasteControl` at the top; Copy lives in the detail view.
struct HistoryView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingSettings = false
    @State private var didInitialSetup = false

    var body: some View {
        NavigationStack {
            List {
                statusSection
                if let lastError = appState.lastError {
                    Section {
                        Label(lastError, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }
                historySection
            }
            .navigationTitle("Clipboard")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showingSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await appState.refreshHistory() }
                    } label: {
                        if appState.isLoadingHistory {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(!appState.isConfigured || appState.isLoadingHistory)
                    .accessibilityLabel("Refresh history")
                }
            }
            .refreshable {
                await appState.refreshHistory()
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView()
                    .environmentObject(appState)
            }
            .task {
                guard !didInitialSetup else { return }
                didInitialSetup = true
                await appState.startup()
                // First launch / not set up yet: land the user in
                // Settings instead of an empty list.
                if !appState.isConfigured {
                    showingSettings = true
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                // Returning to the foreground — e.g. after pushing
                // from the Share Extension in another app — refresh
                // so the new entry is already there. Still no
                // polling: this fires once per foregrounding.
                guard newPhase == .active, didInitialSetup,
                      appState.isConfigured, appState.isRegistered,
                      !appState.isLoadingHistory
                else { return }
                Task { await appState.refreshHistory() }
            }
        }
    }

    // MARK: - Sections

    private var statusSection: some View {
        Section {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)
                Text(appState.connectionStatus)
                    .font(.callout)
                Spacer()
                if let name = appState.deviceDisplayName {
                    Text(name)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Connection: \(appState.connectionStatus)")

            VStack(alignment: .leading, spacing: 8) {
                Text("Push Clipboard")
                    .font(.headline)
                Text("Tap Paste to upload the current clipboard text to shared history. Nothing is uploaded automatically.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    PastePushButton(
                        onText: { text in
                            Task { await appState.push(text: text) }
                        },
                        onNoText: {
                            appState.pushFoundNoText()
                        }
                    )
                    .disabled(!appState.isRegistered || appState.isPushing)
                    if appState.isPushing {
                        ProgressView()
                            .accessibilityLabel("Pushing")
                    }
                    Spacer()
                }
                if let statusMessage = appState.statusMessage {
                    Label(statusMessage, systemImage: "checkmark.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var statusColor: Color {
        if appState.isRegistered {
            return .green
        }
        return appState.isConfigured ? .orange : .gray
    }

    /// Device filter menu: All devices, or one registered device.
    private var deviceFilterMenu: some View {
        Menu {
            Button {
                appState.deviceFilter = nil
            } label: {
                if appState.deviceFilter == nil {
                    Label("All devices", systemImage: "checkmark")
                } else {
                    Text("All devices")
                }
            }
            ForEach(appState.devices) { device in
                Button {
                    appState.deviceFilter = device.id
                } label: {
                    if appState.deviceFilter == device.id {
                        Label(device.name, systemImage: "checkmark")
                    } else {
                        Text(device.name)
                    }
                }
            }
        } label: {
            Label(filterLabel, systemImage: "line.3.horizontal.decrease.circle")
                .font(.callout)
        }
        .accessibilityLabel("Filter history by device: \(filterLabel)")
    }

    private var filterLabel: String {
        guard let filter = appState.deviceFilter,
              let device = appState.devices.first(where: { $0.id == filter })
        else { return "All devices" }
        return device.name
    }

    @ViewBuilder
    private var historySection: some View {
        Section {
            if !appState.devices.isEmpty {
                deviceFilterMenu
            }
            if appState.filteredHistory.isEmpty {
                emptyState
            } else {
                ForEach(appState.filteredHistory) { item in
                    NavigationLink {
                        EntryDetailView(item: item)
                            .environmentObject(appState)
                    } label: {
                        historyRow(item)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button {
                            Task { await appState.togglePinned(item) }
                        } label: {
                            Label(
                                item.entry.pinned ? "Unpin" : "Pin",
                                systemImage: item.entry.pinned ? "pin.slash" : "pin"
                            )
                        }
                        .tint(.orange)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            Task { await appState.deleteEntry(item) }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
                if appState.canLoadMore {
                    Button {
                        Task { await appState.loadMoreHistory() }
                    } label: {
                        HStack {
                            Text("Load more")
                            Spacer()
                            if appState.isLoadingMore {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(appState.isLoadingMore)
                    .accessibilityLabel("Load more history entries")
                }
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if appState.isLoadingHistory {
            HStack {
                ProgressView()
                Text("Loading history…")
                    .foregroundStyle(.secondary)
            }
        } else if !appState.isConfigured {
            VStack(alignment: .leading, spacing: 8) {
                Text("Not set up yet")
                    .font(.headline)
                Text("Add the server URL and API token in Settings to see shared history.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Open Settings") {
                    showingSettings = true
                }
            }
            .padding(.vertical, 4)
        } else if appState.deviceFilter != nil && !appState.history.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("No clips from this device")
                    .font(.headline)
                Text("Nothing from \(filterLabel) in the loaded history. Load more, or switch the filter back to All devices.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("No shared clips yet")
                    .font(.headline)
                Text("Copy something on your Mac, or push this iPhone's clipboard above, then refresh.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    private func historyRow(_ item: HistoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.entry.content)
                .lineLimit(3)
            HStack(spacing: 6) {
                if item.entry.pinned {
                    Image(systemName: "pin.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                }
                Text(item.deviceName ?? "Unknown device")
                if item.entry.deviceId == appState.deviceID {
                    Text("This iPhone")
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.15))
                        .clipShape(Capsule())
                }
                Spacer()
                Text(item.entry.clientCreatedAt.formatted(date: .abbreviated, time: .shortened))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(item.entry.pinned ? "Pinned. " : "")\(item.entry.content). From \(item.deviceName ?? "unknown device"), "
                + item.entry.clientCreatedAt.formatted(date: .abbreviated, time: .shortened)
        )
        .accessibilityHint("Opens entry details. Copying happens only from the Copy button there.")
    }
}
