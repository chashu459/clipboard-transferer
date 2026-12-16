import Combine
import Foundation
import SwiftUI
import ClipboardCore

/// UI state for the iOS app. Main-actor isolated; all network work
/// happens in Tasks, never blocking the main thread.
///
/// Lifetime:
/// - `startup()` (called when the history screen first appears)
///   rebuilds the API client from the saved settings, registers this
///   iPhone, and fetches the first history page. It is idempotent.
/// - The API client is rebuilt whenever the server URL or token
///   changes, and the device re-registers, so settings changes take
///   effect without relaunching. The token itself is read from the
///   Keychain on every request (via the client's `tokenProvider`).
///
/// Asymmetric-sync invariant: this client never monitors the
/// clipboard, never polls the server, and never writes remote content
/// to the local pasteboard except from the explicit Copy action
/// (`copyRemoteEntry`). Upload happens only from the explicit Push
/// action (`push(text:)`, fed by `UIPasteControl`). History refresh
/// never touches the pasteboard.
///
/// Nothing here ever logs the token or clipboard contents.
@MainActor
final class AppState: ObservableObject {

    // MARK: - Published UI state

    @Published private(set) var settings: ClientSettings
    @Published private(set) var connectionStatus: String = "Not configured"
    @Published private(set) var history: [HistoryEntry] = []
    /// All registered devices, for the history device filter.
    @Published private(set) var devices: [Device] = []
    /// Device filter for the history list; nil shows every device.
    /// Filtering is client-side over the loaded pages.
    @Published var deviceFilter: UUID?
    @Published private(set) var isLoadingHistory = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var canLoadMore = false
    @Published private(set) var isPushing = false
    @Published private(set) var lastError: String?
    /// Transient toast for the last explicit action ("Copied",
    /// "Token saved", errors). Auto-clears; contains no clipboard
    /// content.
    @Published private(set) var toast: Toast?

    struct Toast: Equatable, Identifiable {
        let id = UUID()
        var message: String
        var isError: Bool
    }

    private var toastTask: Task<Void, Never>?

    func showToast(_ message: String, isError: Bool = false) {
        toastTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            toast = Toast(message: message, isError: isError)
        }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                toast = nil
            }
        }
    }

    /// Records an error for the history screen and surfaces it as a
    /// toast wherever the user currently is.
    private func reportError(_ message: String) {
        lastError = message
        showToast(message, isError: true)
    }
    /// True when both a valid https server URL and a token are configured.
    @Published private(set) var isConfigured = false
    @Published private(set) var hasToken = false
    @Published private(set) var isRegistered = false
    @Published private(set) var deviceDisplayName: String?
    /// This iPhone's device UUID once registered (for marking its own
    /// entries in history).
    @Published private(set) var deviceID: UUID?

    // MARK: - Dependencies (stable for the life of the app)

    private let settingsStore: any SettingsStore
    private let tokenStore: any TokenStore
    private let identityStore: any DeviceIdentityStore
    private let pasteboard: any ClipboardCore.Pasteboard
    /// Name to register with before the user picks one — the iPhone's
    /// local device name, supplied by the app entry point.
    private let defaultDeviceName: String

    // MARK: - Rebuildable client pieces

    private var api: APIClient?
    private var identityManager: DeviceIdentityManager?
    private var historyService: HistoryService?
    private var manualService: ManualClipboardService?
    private var started = false

    /// History page size. The backend accepts 1...100.
    private let pageSize = 100

    init(
        settingsStore: any SettingsStore = UserDefaultsSettingsStore(),
        tokenStore: any TokenStore = KeychainTokenStore(),
        identityStore: any DeviceIdentityStore = UserDefaultsDeviceIdentityStore(),
        pasteboard: any ClipboardCore.Pasteboard = UIPasteboardAdapter(),
        defaultDeviceName: String = "iPhone"
    ) {
        self.settingsStore = settingsStore
        self.tokenStore = tokenStore
        self.identityStore = identityStore
        self.pasteboard = pasteboard
        self.defaultDeviceName = defaultDeviceName
        self.settings = settingsStore.load() ?? ClientSettings()
        rebuildClient()
    }

    // MARK: - Startup

    /// First-launch setup: build the client, register this iPhone, and
    /// fetch the first history page. Safe to call repeatedly; only the
    /// first call does work. Never reads or uploads the clipboard.
    func startup() async {
        guard !started else { return }
        started = true
        rebuildClient()
        guard isConfigured else { return }
        await register()
        if isRegistered {
            await refreshHistory()
        }
    }

    // MARK: - Settings changes

    /// Saves a new server URL and reconnects. An empty URL clears the
    /// configuration; a non-empty but invalid URL is saved as typed and
    /// reported, so the user can see and fix it. Only https URLs are
    /// accepted.
    func saveServerURL(_ urlString: String) async {
        settings.serverBaseURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        settingsStore.save(settings)
        if settings.serverBaseURL.isEmpty {
            lastError = nil
            showToast("Server URL cleared")
            rebuildClient()
            return
        }
        guard settings.normalizedBaseURL() != nil else {
            reportError("That server URL doesn't look valid. Use an https URL with a host, e.g. https://nas.<tailnet>.ts.net")
            rebuildClient()
            return
        }
        lastError = nil
        showToast("Server URL saved")
        await reconnect()
    }

    /// Saves a new token to the Keychain and reconnects. The token
    /// value is never logged.
    func saveToken(_ token: String) async {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            reportError("The token is empty — paste the API token and try again.")
            return
        }
        do {
            try tokenStore.saveToken(trimmed)
            hasToken = true
            lastError = nil
            showToast("Token saved")
            await reconnect()
        } catch {
            reportError("Could not save the token in the Keychain.")
        }
    }

    /// Renames this iPhone (same device UUID, new display name) and
    /// re-registers. The name is mirrored into settings so the
    /// Settings field repopulates; the identity store remains
    /// authoritative.
    func renameDevice(to name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            reportError("Device name is empty.")
            return
        }
        guard let manager = identityManager else {
            reportError("Configure the server URL and token first.")
            return
        }
        do {
            let device = try await manager.rename(to: trimmed)
            deviceDisplayName = device.name
            settings.deviceName = trimmed
            settingsStore.save(settings)
            lastError = nil
            showToast("Name saved")
        } catch let error as APIError {
            reportError(error.userMessage)
        } catch {
            reportError(error.localizedDescription)
        }
    }

    // MARK: - History

    /// Fetches the newest history page. Never touches the pasteboard.
    /// Called when the history screen opens, from pull-to-refresh, and
    /// from the Refresh button — never on a timer.
    func refreshHistory() async {
        guard let service = historyService else {
            reportError("Configure the server URL and token first.")
            return
        }
        isLoadingHistory = true
        defer { isLoadingHistory = false }
        do {
            let page = try await service.fetchPage(limit: pageSize, offset: 0)
            history = page
            canLoadMore = page.count == pageSize
            lastError = nil
            if isRegistered {
                connectionStatus = "Connected"
            }
            await fetchDevices()
        } catch let error as APIError {
            reportError(error.userMessage)
        } catch {
            reportError(error.localizedDescription)
        }
    }

    /// Fetches the next history page and appends it. Entries are
    /// deduplicated by id, since a clip pushed between page fetches
    /// shifts offsets and could otherwise repeat a row.
    func loadMoreHistory() async {
        guard let service = historyService, canLoadMore, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await service.fetchPage(limit: pageSize, offset: history.count)
            let known = Set(history.map(\.id))
            history.append(contentsOf: page.filter { !known.contains($0.id) })
            canLoadMore = page.count == pageSize
            lastError = nil
        } catch let error as APIError {
            reportError(error.userMessage)
        } catch {
            reportError(error.localizedDescription)
        }
    }

    /// Explicit delete: removes the entry from shared history on the
    /// server, then from the local list. No undo — the swipe that
    /// triggers this is the confirmation.
    func deleteEntry(_ item: HistoryEntry) async {
        guard let service = historyService else {
            reportError("Configure the server URL and token first.")
            return
        }
        do {
            try await service.deleteEntry(id: item.id)
            history.removeAll { $0.id == item.id }
            lastError = nil
            showToast("Deleted")
        } catch let error as APIError {
            reportError(error.userMessage)
        } catch {
            reportError(error.localizedDescription)
        }
    }

    /// Explicit clear: empties shared history on the server,
    /// pinned entries included, then the local list.
    func clearSharedHistory() async {
        guard let service = historyService else {
            reportError("Configure the server URL and token first.")
            return
        }
        do {
            try await service.clearHistory()
            history = []
            canLoadMore = false
            lastError = nil
            showToast("History cleared")
        } catch let error as APIError {
            reportError(error.userMessage)
        } catch {
            reportError(error.localizedDescription)
        }
    }

    /// Explicit clear of this iPhone's own clipboard. Uploads
    /// nothing; shared history is untouched.
    func clearLocalClipboard() {
        if pasteboard.clear() {
            showToast("Clipboard cleared")
        } else {
            reportError("Could not clear the clipboard.")
        }
    }

    /// Explicit pin/unpin. Pinned entries sort to the top and are
    /// exempt from the server's retention pruning.
    func togglePinned(_ item: HistoryEntry) async {
        guard let service = historyService else {
            reportError("Configure the server URL and token first.")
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
            showToast(updated.pinned ? "Pinned" : "Unpinned")
        } catch let error as APIError {
            reportError(error.userMessage)
        } catch {
            reportError(error.localizedDescription)
        }
    }

    // MARK: - Explicit clipboard actions

    /// Explicit Push: uploads text handed over by the `UIPasteControl`
    /// tap. Each push is a distinct event with a fresh UUID, even for
    /// identical content. On success the new entry is shown at the top
    /// of history immediately.
    func push(text: String) async {
        guard let service = manualService else {
            reportError("This iPhone isn't registered yet — check Settings and try again.")
            return
        }
        isPushing = true
        defer { isPushing = false }
        do {
            let result = try await service.push(text: text)
            let entry = result.entry
            lastError = nil
            showToast(result.isDuplicate ? "Already in history" : "Pushed")
            if let deviceFilter, deviceFilter != entry.deviceId {
                self.deviceFilter = nil
            }
            let existingName = history.first { $0.id == entry.id }?.deviceName
            let resolvedName = existingName
                ?? devices.first { $0.id == entry.deviceId }?.name
                ?? (entry.deviceId == deviceID ? deviceDisplayName : nil)
            let row = HistoryEntry(entry: entry, deviceName: resolvedName)
            history.removeAll { $0.id == entry.id }
            history.append(row)
            // Pinned entries stay above the new (unpinned) push.
            history = HistoryService.sortedForDisplay(history)
        } catch ManualClipboardError.emptyClipboard {
            reportError("The clipboard has no plain text to push.")
        } catch let error as APIError {
            reportError(error.userMessage)
        } catch {
            reportError(error.localizedDescription)
        }
    }

    /// The paste control delivered no usable plain text (empty
    /// clipboard, image/files only, or the content went away).
    func pushFoundNoText() {
        reportError("The clipboard has no plain text to push.")
    }

    /// Explicit per-entry Copy: the ONLY place remote content is
    /// written to the local pasteboard. Returns true on success so the
    /// detail view can show its confirmation.
    @discardableResult
    func copyRemoteEntry(_ entry: Entry) -> Bool {
        guard let service = manualService else {
            reportError("This iPhone isn't registered yet — check Settings and try again.")
            return false
        }
        do {
            try service.copyRemoteEntry(entry)
            lastError = nil
            showToast("Copied")
            return true
        } catch {
            reportError("Could not write to the clipboard.")
            return false
        }
    }

    // MARK: - Connection test

    /// Runs the core `testConnection` check and returns a plain-words
    /// result for the UI, distinguishing unreachable, TLS failure,
    /// authentication failure, and success.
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
            // TLS/certificate failures surface as transport errors;
            // name them plainly when the system message says so.
            if message.localizedCaseInsensitiveContains("certificate")
                || message.localizedCaseInsensitiveContains("SSL")
                || message.localizedCaseInsensitiveContains("TLS") {
                return "TLS/certificate failure: \(message) Check the server URL is the Tailscale Serve HTTPS endpoint."
            }
            return "Cannot reach the server: \(message) Check the URL and that Tailscale is connected on this iPhone."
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

    /// Refreshes the device list behind the history filter. Failure
    /// is non-fatal: history itself already loaded.
    private func fetchDevices() async {
        guard let api else { return }
        if let fetched = try? await api.listDevices() {
            devices = fetched.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        }
    }

    /// Rebuilds the client after a settings change and, when fully
    /// configured, re-registers and refreshes history.
    private func reconnect() async {
        rebuildClient()
        guard isConfigured else { return }
        if !started {
            await startup()
            return
        }
        await register()
        if isRegistered {
            await refreshHistory()
        }
    }

    /// (Re)builds the API client and everything derived from it from
    /// the current settings. Clears the registration, which is
    /// re-established by `register()`.
    private func rebuildClient() {
        api = nil
        identityManager = nil
        historyService = nil
        manualService = nil
        deviceID = nil
        isRegistered = false
        deviceDisplayName = nil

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
            registrar: APIClientDeviceRegistrar(api: client),
            platform: "ios"
        )
        historyService = HistoryService(api: client)
    }

    /// Registers this iPhone (generating and persisting a UUID on first
    /// launch) and builds the manual push/copy service. Re-registering
    /// on later launches updates `last_seen_at` on the server.
    private func register() async {
        guard let manager = identityManager, let api else { return }
        let defaultName = settings.deviceName ?? defaultDeviceName
        do {
            let device = try await manager.ensureRegistered(defaultName: defaultName)
            deviceID = device.id
            isRegistered = true
            deviceDisplayName = device.name
            manualService = ManualClipboardService(
                pasteboard: pasteboard,
                uploader: APIClientEntryUploader(api: api),
                deviceID: device.id
            )
            lastError = nil
            connectionStatus = "Connected"
        } catch let error as APIError {
            reportError(error.userMessage)
            connectionStatus = "Connection failed"
        } catch {
            reportError(error.localizedDescription)
            connectionStatus = "Connection failed"
        }
    }
}
