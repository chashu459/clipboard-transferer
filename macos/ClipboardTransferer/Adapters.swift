import AppKit
import Foundation
import Security
import ClipboardCore

// MARK: - Pasteboard

/// `Pasteboard` backed by `NSPasteboard.general`.
///
/// Plain text only, per the M2 scope. The monitor never clears the
/// pasteboard and never writes to it except for the explicit "Copy"
/// action on a remote entry (via `writePlainText`). Never logs
/// clipboard content.
// Qualified: AppKit/SwiftUI also export a `Pasteboard` type on newer
// SDKs, so the unqualified name is ambiguous in the app target.
final class NSPasteboardAdapter: ClipboardCore.Pasteboard, @unchecked Sendable {
    // NSPasteboard is not formally Sendable; the general pasteboard's
    // accessors are safe to call from any thread, and the monitor only
    // calls these from its own actor context or the main actor.
    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    var changeCount: Int {
        pasteboard.changeCount
    }

    func plainText() -> String? {
        pasteboard.string(forType: .string)
    }

    @discardableResult
    func writePlainText(_ text: String) -> Bool {
        _ = pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }
}

// MARK: - Token store (Keychain)

/// `TokenStore` backed by the macOS Keychain (Security framework).
///
/// One generic-password item: service `com.clipboard-transferer.api-token`,
/// account `api-token`. The token is never written to UserDefaults, a
/// file, or a log, and never leaves this type except as the return value
/// of `loadToken()`.
final class KeychainTokenStore: TokenStore, Sendable {
    private static let service = "com.clipboard-transferer.api-token"
    private static let account = "api-token"

    init() {}

    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func loadToken() -> String? {
        var query = Self.baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    func saveToken(_ token: String) throws {
        guard let data = token.data(using: .utf8) else {
            throw TokenStoreError.saveFailed("Token is not valid UTF-8.")
        }
        var status = SecItemUpdate(
            Self.baseQuery() as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if status == errSecItemNotFound {
            var addQuery = Self.baseQuery()
            addQuery[kSecValueData as String] = data
            status = SecItemAdd(addQuery as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw TokenStoreError.saveFailed("Keychain save failed (OSStatus \(status)).")
        }
    }

    func deleteToken() throws {
        let status = SecItemDelete(Self.baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw TokenStoreError.deleteFailed("Keychain delete failed (OSStatus \(status)).")
        }
    }
}

// MARK: - Device identity store (UserDefaults)

/// `DeviceIdentityStore` backed by UserDefaults.
///
/// The UUID is generated once by `DeviceIdentityManager` and must
/// survive restarts — a new UUID per launch would register a new device
/// every time and break history attribution. The token never lives here.
final class UserDefaultsDeviceIdentityStore: DeviceIdentityStore, @unchecked Sendable {
    // UserDefaults is thread-safe; @unchecked Sendable covers the
    // formal conformance only.
    private let defaults: UserDefaults

    private enum Keys {
        static let deviceID = "com.clipboard-transferer.device-id"
        static let deviceName = "com.clipboard-transferer.device-name"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadDeviceID() -> UUID? {
        guard let string = defaults.string(forKey: Keys.deviceID) else {
            return nil
        }
        return UUID(uuidString: string)
    }

    func saveDeviceID(_ id: UUID) {
        defaults.set(id.uuidString, forKey: Keys.deviceID)
    }

    func loadDeviceName() -> String? {
        defaults.string(forKey: Keys.deviceName)
    }

    func saveDeviceName(_ name: String) {
        defaults.set(name, forKey: Keys.deviceName)
    }
}

// MARK: - Settings store (UserDefaults)

/// `SettingsStore` backed by UserDefaults.
///
/// `ClientSettings` is stored as a single JSON blob. The API token is
/// deliberately NOT part of `ClientSettings` — it lives in the Keychain.
final class UserDefaultsSettingsStore: SettingsStore, @unchecked Sendable {
    // UserDefaults is thread-safe; @unchecked Sendable covers the
    // formal conformance only.
    private let defaults: UserDefaults

    private static let key = "com.clipboard-transferer.settings"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> ClientSettings? {
        guard let data = defaults.data(forKey: Self.key) else {
            return nil
        }
        return try? JSONDecoder().decode(ClientSettings.self, from: data)
    }

    func save(_ settings: ClientSettings) {
        guard let data = try? JSONEncoder().encode(settings) else {
            return
        }
        defaults.set(data, forKey: Self.key)
    }
}
