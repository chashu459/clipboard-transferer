import Foundation

/// Tests whether the app can reach and authenticate to the server.
///
/// Steps: `GET /health` (no auth) to prove the server is reachable,
/// then an authenticated `GET /v1/entries?limit=1` to prove the token
/// works. Failures are reported as a `ConnectionTestResult` the UI can
/// show verbatim — never as a bare error.
public func testConnection(api: APIClient) async -> ConnectionTestResult {
    do {
        guard try await api.health() else {
            return .serverError(status: 200, detail: "health check did not return ok")
        }
    } catch let error as APIError {
        switch error {
        case .transport(let message):
            return .unreachable(message)
        case .serverError(let status, let detail):
            return .serverError(status: status, detail: detail)
        case .decoding, .invalidResponse:
            return .serverError(status: 0, detail: error.userMessage)
        default:
            return .unreachable(error.userMessage)
        }
    } catch {
        return .unreachable(error.localizedDescription)
    }

    do {
        _ = try await api.listEntries(limit: 1, offset: 0)
        return .ok
    } catch let error as APIError {
        switch error {
        case .missingToken:
            return .invalidConfiguration("No API token is configured. Add it in Settings.")
        case .unauthorized:
            return .unauthorized
        case .transport(let message):
            return .unreachable(message)
        case .serverError(let status, let detail):
            return .serverError(status: status, detail: detail)
        default:
            return .serverError(status: 0, detail: error.userMessage)
        }
    } catch {
        return .unreachable(error.localizedDescription)
    }
}
