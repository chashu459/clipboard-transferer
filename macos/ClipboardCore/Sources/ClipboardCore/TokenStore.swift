import Foundation

/// Storage for the API token.
///
/// The token must never live in UserDefaults, a plaintext file, or the
/// repository. In the app target this protocol is implemented with the
/// macOS Keychain (Security framework). This in-memory implementation
/// exists for tests and for previews only — it never persists anything.
public protocol TokenStore: Sendable {
    func loadToken() -> String?
    func saveToken(_ token: String) throws
    func deleteToken() throws
}

public enum TokenStoreError: Error, Sendable {
    case saveFailed(String)
    case deleteFailed(String)
}

/// Non-persisting token store. Used by tests; never use it in the app.
public final class InMemoryTokenStore: TokenStore, @unchecked Sendable {
    private var token: String?

    public init(token: String? = nil) {
        self.token = token
    }

    public func loadToken() -> String? { token }

    public func saveToken(_ token: String) throws {
        self.token = token
    }

    public func deleteToken() throws {
        token = nil
    }
}
