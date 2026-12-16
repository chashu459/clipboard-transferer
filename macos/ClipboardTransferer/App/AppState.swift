import Combine
import Foundation
import ClipboardCore

/// UI state for the menu-bar app. Main-actor isolated; all network work
/// happens in Tasks, never on the main thread.
///
/// Lifetime:
/// - `startup()` (called when the popover first appears) rebuilds the
///   API client from the saved settings, registers this Mac, and starts
///   monitoring when enabled. It is idempotent.
/// - The API client is rebuilt whenever the server URL or token changes.
///   The token itself is read from the Keychain on every request (via the
///   client's `tokenProvider`), so a token change takes effect
///   immediately even without a rebuild; a URL change always rebuilds.
///
/// Central product rule, enforced here and in `ClipboardMonitor`:
/// local clipboard changes may auto-upload, but remote content is never
/// written to the local pasteboard except by the explicit per-entry Copy
/// action (`copyRemoteEntry`). History refresh never touches the
/// pasteboard.
///
/// Nothing here ever logs the token or clipboard contents.
@MainActor
final class AppState: ObservableObject {

    // MARK: - Published UI state

    @Published private(set) var settings: ClientSettings
    @Published private(set) var connectionStatus: String = "Not configured"
    @Published private(set) var monitorStatus = MonitorStatus()
    @Published private(set) var history: [HistoryEntry] = []
    @Published private(set) var lastError: String?
    /// True when both a valid server URL and a token are configured.
    @Published private(set) var isConfigured = false
    @Published private(set) var hasToken = false
    @Published private(set) var isRegistered = false
    @Published private(set) var deviceDisplayName: String?

    // MARK: - Dependencies (stable for the life of the app)

    private let settingsStore: any SettingsStore
    private let tokenStore: any TokenStore
    private let identityStore: any DeviceIdentityStore
    private let pasteboard: any ClipboardCore.Pasteboard

    // MARK: - Rebuildable client pieces

    private var api: APIClient?
    private var identityManager: DeviceIdentityManager?
    private var historyService: HistoryService?
    private var monitor: ClipboardMonitor?
    private var registeredDeviceID: UUID?
    private var statusTimer: Task<Void, Never>?
    private var started = false

    init(
        settingsStore: any SettingsStore = UserDefaultsSettingsStore(),
        tokenStore: any TokenStore = KeychainTokenStore(),
        identityStore: any DeviceIdentityStore = UserDefaultsDeviceIdentityStore(),
        pasteboard: any ClipboardCore.Pasteboard = NSPasteboardAdapter()
    ) {
        self.settingsStore = settingsStore
        self.tokenStore = tokenStore
        self.identityStore = identityStore
        self.pasteboard = pasteboard
        self.settings = settingsStore.load() ?? ClientSettings()
        rebuildClient()
    }

    // MARK: - Startup / shutdown

    /// First-launch setup: build the client, register this Mac, and
    /// start monitoring when enabled. Safe to call repeatedly; only the
    /// first call does work.
    func startup() async {
        guard !started else { return }
        started = true
        rebuildClient()
        guard isConfigured else { return }
        await registerAndStartMonitoring()
    }

    /// Stops monitoring and the status timer. Called from the Quit
    /// button (and best-effort on app termination); the process exiting
    /// ends the polling task either way.
    func shutdown() async {
        statusTimer?.cancel()
        statusTimer = nil
        await stopMonitoring()
    }

    // MARK: - Settings changes

    /// Saves a new server URL and reconnects. An empty URL clears the
    /// configuration; a non-empty but invalid URL is saved as typed and
    /// reported, so the user can see and fix it.
    func saveServerURL(_ urlString: String) async {
        settings.serverBaseURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        settingsStore.save(settings)
        if settings.serverBaseURL.isEmpty {
            lastError = nil
            rebuildClient()
            return
        }
        guard settings.normalizedBaseURL() != nil else {
            lastError = "That server URL doesn't look valid. Use an https URL with a host, e.g. https://nas.<tailnet>.ts.net"
            rebuildClient()
            return
        }
        lastError = nil
        rebuildClient()
        if isConfigured {
            await registerAndStartMonitoring()
        }
    }

    /// Saves a new token to the Keychain and reconnects. The token value
    /// is never logged.
    func saveToken(_ token: String) async {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            lastError = "The token is empty — paste the API token and try again."
            return
        }
        do {
            try tokenStore.saveToken(trimmed)
            hasToken = true
            lastError = nil
            if !started {
                await startup()
            } else {
                rebuildClient()
                if isConfigured {
                    await registerAndStartMonitoring()
                }
            }
        } catch {
            lastError = "Could not save the token in the Keychain."
        }
    }

    func setMonitoringEnabled(_ enabled: Bool) async {
        settings.monitoringEnabled = enabled
        settingsStore.save(settings)
        if enabled {
            if registeredDeviceID != nil {
                await startMonitoring()
            } else {
                await registerAndStartMonitoring()
            }
        } else {
            await stopMonitoring()
        }
    }

    /// Renames this Mac (same device UUID, new display name) and
    /// re-registers. The name is mirrored into settings so the Settings
    /// field repopulates; the identity store remains authoritative.
    func renameDevice(to name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            lastError = "Device name is empty."
            return
        }
        guard let manager = identityManager else {
            lastError = "Configure the server URL and token first."
            return
        }
        do {
            let device = try await manager.rename(to: trimmed)
            deviceDisplayName = device.name
            settings.deviceName = trimmed
            settingsStore.save(settings)
            lastError = nil
        } catch let error as APIError {
            lastError = error.userMessage
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Monitoring actions

    func toggleMonitoringPause() async {
        guard let monitor else { return }
        if await monitor.isPaused {
            await monitor.resume()
        } else {
            await monitor.pause()
        }
        await refreshMonitorStatus()
    }

    /// Explicit "Push Current Clipboard": uploads the current text now,
    /// even if it equals the last uploaded text, and even while paused.
    func pushCurrentClipboard() async {
        guard let monitor = ensureMonitor() else {
            lastError = "This Mac isn't registered yet — check Settings and try again."
            return
        }
        do {
            try await monitor.pushCurrentClipboard()
            lastError = nil
            await refreshMonitorStatus()
        } catch let error as APIError {
            lastError = error.userMessage
            await refreshMonitorStatus()
        } catch let error as MonitorError {
            switch error {
            case .emptyClipboard:
                lastError = "The clipboard has no plain text to push."
            case .pasteboardWriteFailed:
                lastError = "Could not write to the clipboard."
            case .notRunning:
                lastError = "Monitoring isn't running."
            }
            await refreshMonitorStatus()
        } catch {
            lastError = error.localizedDescription
            await refreshMonitorStatus()
        }
    }

    /// Explicit per-entry Copy: the ONLY place remote content is written
    /// to the local pasteboard. Works even when monitoring is paused or
    /// off, as long as this Mac is registered.
    func copyRemoteEntry(_ entry: Entry) async {
        guard let monitor = ensureMonitor() else {
            lastError = "This Mac isn't registered yet — check Settings and try again."
            return
        }
        await monitor.copyRemoteEntry(entry)
        await refreshMonitorStatus()
    }

    // MARK: - History + connection test

    /// Fetches the newest history entries. Never touches the pasteboard.
    /// Called from the popover opening and the Refresh History button —
    /// never on a timer.
    func refreshHistory() async {
        guard let service = historyService else {
            lastError = "Configure the server URL and token first."
            return
        }
        do {
            history = try await service.fetchUpTo(50)
            lastError = nil
        } catch let error as APIError {
            lastError = error.userMessage
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Explicit delete: removes the entry from shared history on the
    /// server, then from the local list.
    func deleteEntry(_ item: HistoryEntry) async {
        guard let service = historyService else {
            lastError = "Configure the server URL and token first."
            return
        }
        do {
            try await service.deleteEntry(id: item.id)
            history.removeAll { $0.id == item.id }
            lastError = nil
        } catch let error as APIError {
            lastError = error.userMessage
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Explicit pin/unpin. Pinned entries sort to the top and are
    /// exempt from the server's retention pruning.
    func togglePinned(_ item: HistoryEntry) async {
        guard let service = historyService else {
            lastError = "Configure the server URL and token first."
            return
        }
        do {
            let updated = try await service.setPinned(
                id: item.id, pinned: !item.entry.pinned
            )
            if let index = history.firstIndex(where: { $0.id == item.id }) {
                history[index].entry = updated
                history = HistoryService.sortedForDisplay(history)
            }
            lastError = nil
        } catch let error as APIError {
            lastError = error.userMessage
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Runs the core `testConnection` check and returns a plain-words
    /// result for the UI.
    func runConnectionTest() async -> String {
        guard let api else {
            return "Not configured yet — add the server URL and API token first."
        }
        switch await testConnection(api: api) {
        case .ok:
            return "Connection OK — the server is reachable and the token works."
        case .invalidConfiguration(let message):
            return message
        case .unreachable(let message):
            return "Cannot reach the server: \(message)"
        case .unauthorized:
            return "The server rejected the API token (401). Check the token in Settings."
        case .serverError(let status, let detail):
            if status == 0 {
                return "Server error: \(detail ?? "unknown error")"
            }
            return "Server error (\(status)): \(detail ?? "no detail")"
        }
    }

    // MARK: - Private plumbing

    /// (Re)builds the API client and everything derived from it from the
    /// current settings. Stops the old monitor first — it holds the old
    /// uploader — and clears the registration, which is re-established
    /// by `registerAndStartMonitoring()`.
    private func rebuildClient() {
        if let oldMonitor = monitor {
            monitor = nil
            Task { await oldMonitor.stop() }
        }
        statusTimer?.cancel()
        statusTimer = nil
        api = nil
        identityManager = nil
        historyService = nil
        registeredDeviceID = nil
        isRegistered = false
        deviceDisplayName = nil
        monitorStatus = MonitorStatus()

        guard let baseURL = settings.normalizedBaseURL() else {
            connectionStatus = "Add the server URL in Settings."
            isConfigured = false
            hasToken = false
            return
        }
        let token = tokenStore.loadToken()
        hasToken = !(token ?? "").isEmpty
        isConfigured = hasToken
        if hasToken {
            connectionStatus = "Configured — not connected yet"
        } else {
            connectionStatus = "Add the API token in Settings."
        }
        // The client is built whenever the URL is valid, even without a
        // token, so Test Connection can still report reachability and
        // the missing-token case precisely. The token provider reads the
        // Keychain on every request, so token changes apply immediately.
        let store = tokenStore
        let client = APIClient(
            baseURL: baseURL,
            tokenProvider: { [store] in store.loadToken() }
        )
        api = client
        identityManager = DeviceIdentityManager(
            store: identityStore,
            registrar: APIClientDeviceRegistrar(api: client)
        )
        historyService = HistoryService(api: client)
    }

    /// Registers this Mac (generating and persisting a UUID on first
    /// launch) and starts monitoring when enabled. The monitor instance
    /// is created even when monitoring is disabled, so the explicit Copy
    /// action still works.
    private func registerAndStartMonitoring() async {
        guard let manager = identityManager else { return }
        let defaultName = settings.deviceName
            ?? Host.current().localizedName
            ?? "Mac"
        do {
            let device = try await manager.ensureRegistered(defaultName: defaultName)
            registeredDeviceID = device.id
            isRegistered = true
            deviceDisplayName = device.name
            lastError = nil
            connectionStatus = "Connected"
            if settings.monitoringEnabled {
                await startMonitoring()
            } else {
                _ = ensureMonitor()
                await refreshMonitorStatus()
            }
        } catch let error as APIError {
            lastError = error.userMessage
            connectionStatus = "Connection failed"
        } catch {
            lastError = error.localizedDescription
            connectionStatus = "Connection failed"
        }
    }

    /// Returns the monitor, creating it on demand from the current API
    /// client and registered device ID. The monitor is created stopped;
    /// `startMonitoring()` starts its polling loop.
    private func ensureMonitor() -> ClipboardMonitor? {
        if let monitor { return monitor }
        guard let api, let deviceID = registeredDeviceID else { return nil }
        let created = ClipboardMonitor(
            pasteboard: pasteboard,
            uploader: APIClientEntryUploader(api: api),
            deviceID: deviceID
        )
        monitor = created
        return created
    }

    private func startMonitoring() async {
        guard let monitor = ensureMonitor() else { return }
        await monitor.start()
        startStatusPolling()
        await refreshMonitorStatus()
    }

    /// Stops the polling loop but keeps the monitor instance, so the
    /// explicit Copy and Push actions still work while monitoring is off.
    private func stopMonitoring() async {
        if let monitor {
            await monitor.stop()
        }
        await refreshMonitorStatus()
    }

    /// Polls `monitor.status` once a second so the UI's last-upload time
    /// and pending/error state stay current. The app lives for the whole
    /// process lifetime, so the strong capture is intentional.
    private func startStatusPolling() {
        statusTimer?.cancel()
        statusTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                await self.refreshMonitorStatus()
            }
        }
    }

    private func refreshMonitorStatus() async {
        guard let monitor else {
            monitorStatus = MonitorStatus()
            return
        }
        monitorStatus = await monitor.status
    }
}
