import Foundation
import UIKit
import ClipboardCore

// Member of BOTH the app target and the Share Extension target (see
// ios/README.md). The one-shot client used outside the app's main UI:
// the share extension and the App Intents build an API client from
// the shared configuration (App Group settings + Keychain token),
// register as this same iPhone, and push/fetch through the same
// ClipboardCore paths the app uses. No second API implementation.

/// Plain-words failure for the share extension / intents. Messages
/// never contain the token or shared content.
enum SharedClientError: Error, LocalizedError {
    /// Server URL and/or token not configured (or not yet migrated
    /// into the App Group — see `SharedStorage`).
    case notConfigured

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Clipboard Transferer isn't set up yet. Open the app, add the server URL and API token in Settings, then try again."
        }
    }
}

enum SharedClient {
    /// True when a valid https server URL and a token are available
    /// in shared storage. Lets the share sheet explain itself before
    /// offering a Push button that cannot work.
    static var isConfigured: Bool {
        let settings = UserDefaultsSettingsStore().load() ?? ClientSettings()
        guard settings.normalizedBaseURL() != nil else { return false }
        let token = KeychainTokenStore().loadToken()
        return !(token ?? "").isEmpty
    }

    /// Pushes explicitly shared text into shared history as this
    /// iPhone (same device UUID as the app). Each push is a distinct
    /// event with a fresh UUID. Throws `SharedClientError` when
    /// unconfigured, `ManualClipboardError.emptyClipboard` for empty
    /// text, or `APIError` for server/transport failures.
    @discardableResult
    static func push(text: String) async throws -> PushResult {
        let api = try makeAPI()
        let settings = UserDefaultsSettingsStore().load() ?? ClientSettings()
        let identity = DeviceIdentityManager(
            store: UserDefaultsDeviceIdentityStore(),
            registrar: APIClientDeviceRegistrar(api: api),
            platform: "ios"
        )
        // Same default-name rule as the app: the Settings override if
        // set, else the device's local name. When the app has already
        // registered, the stored name wins inside ensureRegistered.
        // UIDevice is main-actor isolated, so hop to the main actor
        // for the fallback name instead of reading it in the
        // nonisolated `??` autoclosure.
        let defaultName: String
        if let configuredName = settings.deviceName {
            defaultName = configuredName
        } else {
            defaultName = await MainActor.run { UIDevice.current.name }
        }
        let device = try await identity.ensureRegistered(
            defaultName: defaultName
        )
        let service = ManualClipboardService(
            pasteboard: UIPasteboardAdapter(),
            uploader: APIClientEntryUploader(api: api),
            deviceID: device.id
        )
        return try await service.push(text: text)
    }

    /// The newest shared entry, or nil when history is empty. Reads
    /// only — never writes the local clipboard.
    static func latestEntry() async throws -> Entry? {
        let api = try makeAPI()
        return try await api.listEntries(limit: 1, offset: 0).first
    }

    /// Builds the API client from shared settings + token, or throws
    /// `SharedClientError.notConfigured`. The token is read from the
    /// Keychain on every request, as in the app.
    private static func makeAPI() throws -> APIClient {
        let settings = UserDefaultsSettingsStore().load() ?? ClientSettings()
        guard let baseURL = settings.normalizedBaseURL() else {
            throw SharedClientError.notConfigured
        }
        let tokenStore = KeychainTokenStore()
        guard let token = tokenStore.loadToken(), !token.isEmpty else {
            throw SharedClientError.notConfigured
        }
        return APIClient(
            baseURL: baseURL,
            tokenProvider: { tokenStore.loadToken() }
        )
    }
}
