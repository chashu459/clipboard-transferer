import Foundation

// MARK: - API models (mirror backend/app/schemas.py)

/// A registered device. `platform` is "macos" or "ios" depending on
/// which client registered it (free-form on the backend).
public struct Device: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var platform: String?
    public var registeredAt: Date
    public var lastSeenAt: Date

    public init(id: UUID, name: String, platform: String?, registeredAt: Date, lastSeenAt: Date) {
        self.id = id
        self.name = name
        self.platform = platform
        self.registeredAt = registeredAt
        self.lastSeenAt = lastSeenAt
    }

    enum CodingKeys: String, CodingKey {
        case id, name, platform
        case registeredAt = "registered_at"
        case lastSeenAt = "last_seen_at"
    }
}

/// One shared clipboard entry. `GET /v1/entries` returns pinned
/// entries first, then newest first. Pinned entries are exempt from
/// the backend's retention pruning.
public struct Entry: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var deviceId: UUID
    public var content: String
    public var clientCreatedAt: Date
    public var serverReceivedAt: Date
    public var pinned: Bool

    public init(id: UUID, deviceId: UUID, content: String, clientCreatedAt: Date, serverReceivedAt: Date, pinned: Bool = false) {
        self.id = id
        self.deviceId = deviceId
        self.content = content
        self.clientCreatedAt = clientCreatedAt
        self.serverReceivedAt = serverReceivedAt
        self.pinned = pinned
    }

    enum CodingKeys: String, CodingKey {
        case id
        case deviceId = "device_id"
        case content
        case clientCreatedAt = "client_created_at"
        case serverReceivedAt = "server_received_at"
        case pinned
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        deviceId = try container.decode(UUID.self, forKey: .deviceId)
        content = try container.decode(String.self, forKey: .content)
        clientCreatedAt = try container.decode(Date.self, forKey: .clientCreatedAt)
        serverReceivedAt = try container.decode(Date.self, forKey: .serverReceivedAt)
        // Older backends (pre-pin) omit the field; treat as unpinned
        // so a client updated before the NAS still decodes history.
        pinned = try container.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
    }
}

/// The payload for `POST /v1/entries`. The `id` is a stable per-copy-event
/// UUID: a retry of the same event reuses the same id so the backend's
/// idempotency check returns the stored entry (200) instead of a duplicate.
public struct EntryUpload: Codable, Sendable, Equatable {
    public var id: UUID
    public var deviceId: UUID
    public var content: String
    public var clientCreatedAt: Date

    public init(id: UUID, deviceId: UUID, content: String, clientCreatedAt: Date) {
        self.id = id
        self.deviceId = deviceId
        self.content = content
        self.clientCreatedAt = clientCreatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case deviceId = "device_id"
        case content
        case clientCreatedAt = "client_created_at"
    }
}

/// A history row with the originating device's display name resolved
/// (entries themselves only carry `deviceId`).
public struct HistoryEntry: Sendable, Equatable, Identifiable {
    public var entry: Entry
    /// Display name of the originating device, or nil if unknown.
    public var deviceName: String?

    public var id: UUID { entry.id }

    public init(entry: Entry, deviceName: String?) {
        self.entry = entry
        self.deviceName = deviceName
    }
}

// MARK: - Errors

/// Errors surfaced by the API client. `userMessage` is safe to show in
/// the UI: it never contains the token or clipboard content.
public enum APIError: Error, Sendable, Equatable {
    /// No token is stored yet (settings incomplete).
    case missingToken
    /// HTTP 401 — the token is wrong or was rotated.
    case unauthorized
    /// HTTP 404.
    case notFound
    /// HTTP 409 — the same entry id was uploaded with different content.
    case conflict(detail: String?)
    /// HTTP 400 / 422 — bad request or validation (e.g. unknown device).
    case invalidRequest(detail: String?)
    /// HTTP 413 — content exceeds the server's byte limit.
    case tooLarge(detail: String?)
    /// HTTP 503 — transient "database is busy"; the same event id may be retried.
    case unavailable(detail: String?)
    /// Any other 4xx/5xx.
    case serverError(status: Int, detail: String?)
    /// No response at all (offline, DNS, TLS, refused).
    case transport(String)
    /// A response that was not HTTP / had no usable body.
    case invalidResponse
    /// The response body could not be decoded.
    case decoding(String)

    public var userMessage: String {
        switch self {
        case .missingToken:
            return "No API token is configured. Add it in Settings."
        case .unauthorized:
            return "The server rejected the API token (401). Check the token in Settings — it may have been rotated on the NAS."
        case .notFound:
            return "The server reported the item was not found (404)."
        case .conflict(let detail):
            return "The server already has a different entry with this id (409). \(detail ?? "")"
        case .invalidRequest(let detail):
            return "The server rejected the request (400). \(detail ?? "")"
        case .tooLarge(let detail):
            return "That clipboard content is too large to upload (413). \(detail ?? "")"
        case .unavailable:
            return "The server is temporarily busy (503). The upload will be retried."
        case .serverError(let status, let detail):
            return "The server returned an error (\(status)). \(detail ?? "")"
        case .transport(let message):
            return "Could not reach the server. Check the server URL and that this device is on the tailnet. (\(message))"
        case .invalidResponse:
            return "The server returned an unexpected response."
        case .decoding(let message):
            return "The server's response could not be understood. (\(message))"
        }
    }

    /// True for errors where retrying the *same* upload (same event id)
    /// is safe and may succeed: transport failures and 503.
    public var isRetryable: Bool {
        switch self {
        case .transport, .unavailable: return true
        default: return false
        }
    }
}

// MARK: - Connection test

public enum ConnectionTestResult: Sendable, Equatable {
    /// `GET /health` ok and an authenticated `GET /v1/entries?limit=1` ok.
    case ok
    case invalidConfiguration(String)
    case unreachable(String)
    case unauthorized
    case serverError(status: Int, detail: String?)
}
