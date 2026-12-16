import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Client for the M1 clipboard-transferer backend.
///
/// - Bearer auth on every route except `GET /health`.
/// - The token is read from `tokenProvider` on every request, so a
///   token changed in Settings takes effect immediately.
/// - No clipboard content and no token are ever logged by this type.
public final class APIClient: Sendable {
    private let baseURL: URL
    private let tokenProvider: @Sendable () -> String?
    private let transport: any HTTPTransport

    /// - Parameters:
    ///   - baseURL: Server base URL, e.g. `https://nas.<tailnet>.ts.net`.
    ///     A trailing slash is tolerated.
    ///   - tokenProvider: Returns the current API token, or nil if none
    ///     is configured.
    ///   - transport: The HTTP transport (URLSession in production,
    ///     a fake in tests).
    public init(
        baseURL: URL,
        tokenProvider: @escaping @Sendable () -> String?,
        transport: any HTTPTransport = URLSessionTransport()
    ) {
        self.baseURL = baseURL
        self.tokenProvider = tokenProvider
        self.transport = transport
    }

    // MARK: - Public API

    /// `GET /health` — no auth. Returns true when the server answers
    /// `{"status": "ok"}`.
    public func health() async throws -> Bool {
        let request = try makeRequest(path: "health", authenticated: false)
        let (data, response) = try await perform(request)
        guard response.statusCode == 200 else {
            throw mapError(status: response.statusCode, data: data)
        }
        struct Health: Decodable { var status: String }
        let health = try decode(Health.self, from: data)
        return health.status == "ok"
    }

    /// `POST /v1/devices` — 201 for a new device, 200 for re-registering
    /// an existing one (updates `last_seen_at`).
    public func registerDevice(id: UUID, name: String, platform: String?) async throws -> Device {
        struct Body: Encodable {
            var id: UUID
            var name: String
            var platform: String?
        }
        let request = try makeRequest(
            path: "v1/devices", method: "POST", authenticated: true,
            body: Body(id: id, name: name, platform: platform)
        )
        let (data, response) = try await perform(request)
        guard (200...201).contains(response.statusCode) else {
            throw mapError(status: response.statusCode, data: data)
        }
        return try decode(Device.self, from: data)
    }

    /// `GET /v1/devices`.
    public func listDevices() async throws -> [Device] {
        let request = try makeRequest(path: "v1/devices", authenticated: true)
        let (data, response) = try await perform(request)
        guard response.statusCode == 200 else {
            throw mapError(status: response.statusCode, data: data)
        }
        return try decode([Device].self, from: data)
    }

    /// `GET /v1/entries?limit=&offset=` — pinned first, then newest.
    public func listEntries(limit: Int = 50, offset: Int = 0) async throws -> [Entry] {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("v1/entries"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "offset", value: String(offset)),
        ]
        guard let url = components.url else { throw APIError.invalidResponse }
        let request = try makeRequest(url: url, authenticated: true)
        let (data, response) = try await perform(request)
        guard response.statusCode == 200 else {
            throw mapError(status: response.statusCode, data: data)
        }
        return try decode([Entry].self, from: data)
    }

    /// `POST /v1/entries` — 201 for a new entry, 200 when the same event
    /// id is retried with identical content (backend idempotency).
    public func createEntry(_ upload: EntryUpload) async throws -> Entry {
        let request = try makeRequest(
            path: "v1/entries", method: "POST", authenticated: true, body: upload
        )
        let (data, response) = try await perform(request)
        guard (200...201).contains(response.statusCode) else {
            throw mapError(status: response.statusCode, data: data)
        }
        return try decode(Entry.self, from: data)
    }

    /// `GET /v1/entries/{id}`.
    ///
    /// The id is lowercased in the path: the backend stores UUIDs in
    /// lowercase (Pydantic normalises them on input) and looks rows up
    /// with a case-sensitive string comparison, so an uppercase
    /// `UUID().uuidString` would 404.
    public func getEntry(id: UUID) async throws -> Entry {
        let request = try makeRequest(path: "v1/entries/\(id.uuidString.lowercased())", authenticated: true)
        let (data, response) = try await perform(request)
        guard response.statusCode == 200 else {
            throw mapError(status: response.statusCode, data: data)
        }
        return try decode(Entry.self, from: data)
    }

    /// `PATCH /v1/entries/{id}` with `{"pinned": ...}` — returns the
    /// updated entry. (Lowercased id, as in `getEntry`.)
    public func setPinned(id: UUID, pinned: Bool) async throws -> Entry {
        struct Body: Encodable { var pinned: Bool }
        let request = try makeRequest(
            path: "v1/entries/\(id.uuidString.lowercased())",
            method: "PATCH", authenticated: true,
            body: Body(pinned: pinned)
        )
        let (data, response) = try await perform(request)
        guard response.statusCode == 200 else {
            throw mapError(status: response.statusCode, data: data)
        }
        return try decode(Entry.self, from: data)
    }

    /// `DELETE /v1/entries` — clears all history, pinned included.
    public func clearEntries() async throws {
        let request = try makeRequest(path: "v1/entries", method: "DELETE", authenticated: true)
        let (data, response) = try await perform(request)
        guard response.statusCode == 204 else {
            throw mapError(status: response.statusCode, data: data)
        }
    }

    /// `DELETE /v1/entries/{id}` — 204 on success.
    /// (Lowercased id, as in `getEntry` — see the note there.)
    public func deleteEntry(id: UUID) async throws {
        let request = try makeRequest(path: "v1/entries/\(id.uuidString.lowercased())", method: "DELETE", authenticated: true)
        let (data, response) = try await perform(request)
        guard response.statusCode == 204 else {
            throw mapError(status: response.statusCode, data: data)
        }
    }

    // MARK: - Request construction

    private func makeRequest(
        path: String,
        method: String = "GET",
        authenticated: Bool
    ) throws -> URLRequest {
        try makeRequest(
            url: baseURL.appendingPathComponent(path),
            method: method,
            authenticated: authenticated
        )
    }

    private func makeRequest<Body: Encodable>(
        path: String,
        method: String = "GET",
        authenticated: Bool,
        body: Body
    ) throws -> URLRequest {
        try makeRequest(
            url: baseURL.appendingPathComponent(path),
            method: method,
            authenticated: authenticated,
            body: body
        )
    }

    private func makeRequest(
        url: URL,
        method: String = "GET",
        authenticated: Bool
    ) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("ClipboardTransferer-macOS/1.0 (M2)", forHTTPHeaderField: "User-Agent")
        if authenticated {
            guard let token = tokenProvider(), !token.isEmpty else {
                throw APIError.missingToken
            }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func makeRequest<Body: Encodable>(
        url: URL,
        method: String = "GET",
        authenticated: Bool,
        body: Body
    ) throws -> URLRequest {
        var request = try makeRequest(url: url, method: method, authenticated: authenticated)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try makeJSONEncoder().encode(body)
        return request
    }

    // MARK: - Transport + errors

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport.send(request)
        } catch let error as APIError {
            throw error
        } catch {
            throw APIError.transport(error.localizedDescription)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try makeJSONDecoder().decode(type, from: data)
        } catch {
            throw APIError.decoding(error.localizedDescription)
        }
    }

    /// Maps an HTTP status to the matching `APIError`, extracting the
    /// server's `{"detail": ...}` message when present.
    func mapError(status: Int, data: Data) -> APIError {
        let detail = (try? makeJSONDecoder().decode(ErrorDetail.self, from: data))?.detail
        switch status {
        case 401: return .unauthorized
        case 404: return .notFound
        case 409: return .conflict(detail: detail)
        case 400, 422: return .invalidRequest(detail: detail)
        case 413: return .tooLarge(detail: detail)
        case 503: return .unavailable(detail: detail)
        default: return .serverError(status: status, detail: detail)
        }
    }
}
