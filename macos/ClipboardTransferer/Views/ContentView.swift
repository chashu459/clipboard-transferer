import SwiftUI
import AppKit
import ClipboardCore

/// The menu-bar popover.
///
/// Everything here is an explicit user action: history refreshes only
/// when the popover opens or Refresh History is tapped, and remote
/// content reaches the local pasteboard only by clicking a history
/// entry (`AppState.copyRemoteEntry`). Nothing here auto-writes to the
/// pasteboard.
struct ContentView: View {
    @EnvironmentObject private var appState: AppState

    @State private var serverURLText = ""
    @State private var tokenText = ""
    @State private var deviceNameText = ""
    @State private var testResult: String?
    @State private var isTestingConnection = false
    @State private var isRefreshingHistory = false
    @State private var hoveredEntryID: UUID?
    @State private var pendingDelete: HistoryEntry?
    @State private var copiedToastVisible = false
    @State private var toastDismissTask: Task<Void, Never>?
    /// nil = automatic: settings shown only while not configured.
    /// Set by tapping the Settings header; reset on each popover open.
    @State private var showSettings: Bool?

    private var settingsVisible: Bool {
        showSettings ?? !appState.isConfigured
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            statusSection
            Divider()
            actionsSection
            Divider()
            historySection
            Divider()
            settingsSection
            Divider()
            quitButton
        }
        .padding(12)
        .frame(width: 340)
        .overlay(alignment: .bottom) {
            if copiedToastVisible {
                Label("Copied", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(radius: 4, y: 2)
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: copiedToastVisible)
        .confirmationDialog(
            "Delete this entry from shared history?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let item = pendingDelete {
                    pendingDelete = nil
                    Task { await appState.deleteEntry(item) }
                }
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        }
        .task {
            await appState.startup()
            if appState.isConfigured {
                await refreshHistory()
            }
        }
        .onAppear {
            // Settings visibility back to automatic on each open:
            // expanded while not configured, collapsed once set up.
            showSettings = nil
            // Refresh on every popover open. The `.task` above may run
            // only once if the window's view persists across opens, so
            // it cannot be relied on for this.
            if appState.isConfigured {
                Task { await refreshHistory() }
            }
            if serverURLText.isEmpty {
                serverURLText = appState.settings.serverBaseURL
            }
            if deviceNameText.isEmpty,
               let name = appState.deviceDisplayName ?? appState.settings.deviceName {
                deviceNameText = name
            }
        }
        .onChange(of: appState.deviceDisplayName) { _, newValue in
            if deviceNameText.isEmpty, let newValue {
                deviceNameText = newValue
            }
        }
    }

    // MARK: - Status

    private var statusSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(statusTitle)
                    .font(.headline)
                Spacer()
                Text(appState.connectionStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(statusDetail)
                .font(.caption)
                .foregroundStyle(.secondary)
            if appState.isRegistered, let name = appState.deviceDisplayName {
                Text("This Mac: \(name)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error = appState.lastError ?? appState.monitorStatus.lastErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private var statusTitle: String {
        guard appState.isConfigured else { return "Not configured" }
        let status = appState.monitorStatus
        if status.isPaused { return "Paused" }
        if status.isRunning { return "Monitoring" }
        if appState.isRegistered { return "Registered — monitor off" }
        return "Starting…"
    }

    private var statusDetail: String {
        let status = appState.monitorStatus
        var parts: [String] = []
        if let lastUploadAt = status.lastUploadAt {
            parts.append("Last upload \(lastUploadAt.formatted(date: .omitted, time: .shortened))")
        } else {
            parts.append("Nothing uploaded yet")
        }
        if status.hasPendingUpload {
            parts.append("Upload pending — will retry")
        }
        return parts.joined(separator: " • ")
    }

    // MARK: - Actions

    private var actionsSection: some View {
        HStack(spacing: 8) {
            Button(appState.monitorStatus.isPaused ? "Resume" : "Pause") {
                Task { await appState.toggleMonitoringPause() }
            }
            .disabled(!appState.monitorStatus.isRunning)
            Button("Push Clipboard") {
                Task { await appState.pushCurrentClipboard() }
            }
            .disabled(!appState.isConfigured)
            Button(isRefreshingHistory ? "Refreshing…" : "Refresh History") {
                Task { await refreshHistory() }
            }
            .disabled(!appState.isConfigured || isRefreshingHistory)
        }
    }

    private func refreshHistory() async {
        guard !isRefreshingHistory else { return }
        isRefreshingHistory = true
        defer { isRefreshingHistory = false }
        await appState.refreshHistory()
    }

    // MARK: - History

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("History")
                .font(.headline)
            if !appState.isConfigured {
                Text("Add the server URL and token below to see shared clips.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if appState.history.isEmpty {
                Text("No shared clips yet. Copy some plain text on any device and it will show up here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(appState.history) { item in
                            historyRow(item)
                        }
                    }
                }
                // Fixed height, not maxHeight: in a self-sizing
                // MenuBarExtra window a ScrollView with only a maximum
                // height can collapse to zero and hide the entries.
                .frame(height: 220)
            }
        }
    }

    /// The whole row is the copy action: click an entry to copy it to
    /// the local clipboard (the only remote-to-local write), with a
    /// brief toast as confirmation. Hover highlights the row so it
    /// reads as tappable.
    private func historyRow(_ item: HistoryEntry) -> some View {
        Button {
            Task {
                await appState.copyRemoteEntry(item.entry)
                showCopiedToast()
            }
        } label: {
            HStack(alignment: .top, spacing: 8) {
                if item.entry.pinned {
                    Image(systemName: "pin.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .accessibilityLabel("Pinned")
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.entry.content)
                        .font(.body)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text("\(item.deviceName ?? "Unknown device") • \(item.entry.clientCreatedAt.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.accentColor.opacity(hoveredEntryID == item.id ? 0.12 : 0))
            )
        }
        .buttonStyle(.plain)
        .disabled(!appState.isRegistered)
        .onHover { hovering in
            hoveredEntryID = hovering ? item.id : nil
        }
        .help("Click to copy — right-click to pin or delete")
        .contextMenu {
            Button {
                Task { await appState.togglePinned(item) }
            } label: {
                Label(
                    item.entry.pinned ? "Unpin" : "Pin",
                    systemImage: item.entry.pinned ? "pin.slash" : "pin"
                )
            }
            Button(role: .destructive) {
                pendingDelete = item
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func showCopiedToast() {
        toastDismissTask?.cancel()
        copiedToastVisible = true
        toastDismissTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copiedToastVisible = false
        }
    }

    // MARK: - Settings

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showSettings = !settingsVisible
                }
            } label: {
                HStack {
                    Text("Settings")
                        .font(.headline)
                    Image(systemName: settingsVisible ? "chevron.down" : "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !appState.isConfigured {
                        Text("Set up to start")
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.15))
                            .clipShape(Capsule())
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if settingsVisible {
            TextField("Server URL, e.g. https://nas.<tailnet>.ts.net", text: $serverURLText)
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("Save URL") {
                    Task { await appState.saveServerURL(serverURLText) }
                }
                .disabled(serverURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
            }
            SecureField("API token", text: $tokenText)
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("Save Token") {
                    Task {
                        await appState.saveToken(tokenText)
                        tokenText = ""
                    }
                }
                .disabled(tokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if appState.hasToken {
                    Text("Token saved in Keychain")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Toggle("Monitor clipboard", isOn: Binding(
                get: { appState.settings.monitoringEnabled },
                set: { newValue in
                    Task { await appState.setMonitoringEnabled(newValue) }
                }
            ))
            TextField("Device name", text: $deviceNameText)
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("Rename Device") {
                    Task { await appState.renameDevice(to: deviceNameText) }
                }
                .disabled(
                    deviceNameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || !appState.isRegistered
                )
                Spacer()
                Button(isTestingConnection ? "Testing…" : "Test Connection") {
                    Task {
                        isTestingConnection = true
                        testResult = await appState.runConnectionTest()
                        isTestingConnection = false
                    }
                }
                .disabled(!appState.isConfigured || isTestingConnection)
            }
            if let testResult {
                Text(testResult)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            }
        }
    }

    // MARK: - Quit

    private var quitButton: some View {
        Button("Quit Clipboard Transferer") {
            Task {
                await appState.shutdown()
                NSApplication.shared.terminate(nil)
            }
        }
    }
}
