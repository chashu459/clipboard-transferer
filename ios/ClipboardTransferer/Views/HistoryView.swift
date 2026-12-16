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
    @State private var searchText = ""

    /// History after the device filter and search field, over the
    /// loaded pages.
    private var visibleHistory: [HistoryEntry] {
        var entries = appState.history
        if let filter = appState.deviceFilter {
            entries = entries.filter { $0.entry.deviceId == filter }
        }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            entries = entries.filter {
                $0.entry.content.localizedCaseInsensitiveContains(query)
                    || ($0.deviceName?.localizedCaseInsensitiveContains(query) ?? false)
            }
        }
        return entries
    }

    private var filterLabel: String {
        guard let filter = appState.deviceFilter,
              let device = appState.devices.first(where: { $0.id == filter })
        else { return "All devices" }
        return device.name
    }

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
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: "Search clips"
            )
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
                    PastePushButton(
                        iconOnly: true,
                        onText: { text in
                            Task { await appState.push(text: text) }
                        },
                        onNoText: {
                            appState.pushFoundNoText()
                        }
                    )
                    .disabled(!appState.isRegistered || appState.isPushing)
                }
                // Break the shared toolbar grouping so Paste and
                // Refresh each get their own circle (iOS 26 glass
                // toolbar); older systems just space them apart.
                if #available(iOS 26.0, *) {
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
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
            .overlay(alignment: .bottom) {
                ToastOverlay()
                    .environmentObject(appState)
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
                if appState.isPushing {
                    ProgressView()
                        .accessibilityLabel("Pushing")
                } else if let name = appState.deviceDisplayName {
                    Text(name)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Connection: \(appState.connectionStatus)")

            .padding(.vertical, 4)
        }
    }

    private var statusColor: Color {
        if appState.isRegistered {
            return .green
        }
        return appState.isConfigured ? .orange : .gray
    }

    @ViewBuilder
    private var historySection: some View {
        Section {
            if !appState.devices.isEmpty {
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
                    HStack {
                        Text(filterLabel)
                        Spacer()
                        Image(systemName: "line.3.horizontal.decrease.circle")
                    }
                    .font(.callout)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Filter history by device: \(filterLabel)")
            }
            if visibleHistory.isEmpty {
                emptyState
            } else {
                ForEach(visibleHistory) { item in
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
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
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
        } else if (!searchText.isEmpty || appState.deviceFilter != nil) && !appState.history.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("No matches")
                    .font(.headline)
                Text("Nothing in the loaded history matches the current search or filter.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("No shared clips yet")
                    .font(.headline)
                Text("Copy something on your Mac, or tap Paste above, then refresh.")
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
                .font(.callout)
                .lineLimit(2)
            Spacer()
            if copiedID == item.id {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
        .onTapGesture {
            detailItem = item
        }
        .highPriorityGesture(
            LongPressGesture(minimumDuration: 0.15)
                .onEnded { _ in
                    guard appState.copyRemoteEntry(item.entry) else { return }
                    copiedID = item.id
                    copiedResetTask?.cancel()
                    copiedResetTask = Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        guard !Task.isCancelled else { return }
                        copiedID = nil
                    }
                }
        )
        .sensoryFeedback(.success, trigger: copiedID) { _, newValue in newValue == item.id }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(item.entry.pinned ? "Pinned. " : "")\(item.entry.content)"
        )
        .accessibilityHint("Tap for details. Long press to copy to this iPhone's clipboard.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Copy") {
            _ = appState.copyRemoteEntry(item.entry)
        }
    }
}
