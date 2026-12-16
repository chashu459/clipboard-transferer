import SwiftUI
import ClipboardCore

/// The main screen: shared clipboard history, newest first.
///
/// Fetches when the screen opens, when the app returns to the
/// foreground (so a clip pushed from the Share Extension or another
/// device is just there), on pull-to-refresh, and from the Refresh
/// button — never on a timer. Tapping an entry copies it directly
/// (the explicit Copy action); the info button opens the detail
/// view with source/date metadata. Push is the `UIPasteControl`
/// at the top.
struct HistoryView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingSettings = false
    @State private var didInitialSetup = false
    @State private var detailItem: HistoryEntry?
    @State private var copiedID: UUID?
    @State private var copiedResetTask: Task<Void, Never>?
    /// Clipboard text captured by the Paste tap, shown as a preview
    /// until Push (uploads) or Cancel (discards). iOS won't let the
    /// app read the clipboard to preview it before that tap.
    @State private var pendingPushText: String?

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
            .sheet(item: $detailItem) { item in
                NavigationStack {
                    EntryDetailView(item: item)
                        .environmentObject(appState)
                }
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
                if let pendingPushText {
                    Text(pendingPushText)
                        .lineLimit(3)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    HStack {
                        Button("Cancel", role: .cancel) {
                            self.pendingPushText = nil
                        }
                        Spacer()
                        if appState.isPushing {
                            ProgressView()
                                .accessibilityLabel("Pushing")
                        }
                        Button("Push") {
                            Task {
                                await appState.push(text: pendingPushText)
                                self.pendingPushText = nil
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!appState.isRegistered || appState.isPushing)
                    }
                } else {
                    HStack {
                        PastePushButton(
                            onText: { text in
                                pendingPushText = text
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
                        if let statusMessage = appState.statusMessage {
                            Label(statusMessage, systemImage: "checkmark.circle")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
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
                    historyRow(item)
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
        HStack(spacing: 8) {
            if item.entry.pinned {
                Image(systemName: "pin.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
            }
            Text(item.entry.content)
                .lineLimit(2)
            Spacer()
            if copiedID == item.id {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
            }
            Button {
                detailItem = item
            } label: {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Entry details")
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture {
            if appState.copyRemoteEntry(item.entry) {
                copiedID = item.id
                copiedResetTask?.cancel()
                copiedResetTask = Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    guard !Task.isCancelled else { return }
                    copiedID = nil
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(item.entry.pinned ? "Pinned. " : "")\(item.entry.content)"
        )
        .accessibilityHint("Tap to copy to this iPhone's clipboard. Info button shows source and date.")
        .accessibilityAddTraits(.isButton)
    }
}
