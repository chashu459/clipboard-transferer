import Foundation

/// Client settings, persisted by the app target in UserDefaults.
/// The API token is deliberately NOT part of this struct — it lives in
/// the Keychain behind `TokenStore`.
public struct ClientSettings: Codable, Sendable, Equatable {
    /// Server base URL as typed by the user, e.g.
    /// `https://nas.<tailnet>.ts.net`. No real URL is embedded anywhere.
    public var serverBaseURL: String
    /// Whether automatic clipboard monitoring is enabled. macOS only —
    /// the iOS app never monitors and ignores this field.
    public var monitoringEnabled: Bool
    /// Device display name override. Nil means "use the device's local
    /// name" (the default at registration time).
    public var deviceName: String?

    public init(serverBaseURL: String = "", monitoringEnabled: Bool = true, deviceName: String? = nil) {
        self.serverBaseURL = serverBaseURL
        self.monitoringEnabled = monitoringEnabled
        self.deviceName = deviceName
    }

    /// The base URL the API client should use, or nil when the settings
    /// are incomplete. Trims whitespace and a trailing slash, and
    /// requires an https URL with a host. Plain http is rejected: the
    /// Bearer token and clipboard contents must never travel
    /// unencrypted, and the deployed endpoint is the Tailscale Serve
    /// HTTPS endpoint.
    public func normalizedBaseURL() -> URL? {
        let trimmed = serverBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withoutSlash = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        guard let url = URL(string: withoutSlash),
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              url.host != nil, !url.host!.isEmpty
        else { return nil }
        return url
    }

    /// True when the settings are enough to attempt a connection.
    public var isConfigured: Bool { normalizedBaseURL() != nil }
}

/// Persistence for `ClientSettings`. The app target implements this with
/// UserDefaults; tests use the in-memory implementation below.
public protocol SettingsStore: Sendable {
    func load() -> ClientSettings?
    func save(_ settings: ClientSettings)
}

/// Non-persisting settings store. Used by tests; never use it in the app.
public final class InMemorySettingsStore: SettingsStore, @unchecked Sendable {
    private var settings: ClientSettings?

    public init(settings: ClientSettings? = nil) {
        self.settings = settings
    }

    public func load() -> ClientSettings? { settings }

    public func save(_ settings: ClientSettings) {
        self.settings = settings
    }
}
