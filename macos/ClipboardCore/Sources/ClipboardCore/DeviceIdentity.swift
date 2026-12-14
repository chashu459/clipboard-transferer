import Foundation

/// Persistence for the device identity. The app target implements this
/// with UserDefaults. The UUID is generated once and must survive
/// restarts — a new UUID per launch would register a new device every
/// time and break history attribution.
public protocol DeviceIdentityStore: Sendable {
    func loadDeviceID() -> UUID?
    func saveDeviceID(_ id: UUID)
    func loadDeviceName() -> String?
    func saveDeviceName(_ name: String)
}

/// Registration against the backend. The real implementation wraps
/// `APIClient.registerDevice`; tests substitute a fake.
public protocol DeviceRegistrar: Sendable {
    func register(deviceID: UUID, name: String, platform: String) async throws -> Device
}

/// Owns the Mac's stable device identity.
///
/// - First launch: generates a UUID, persists it, and registers the
///   device with the default name (the Mac's local computer name,
///   supplied by the caller) and platform `"macos"`.
/// - Later launches: reuses the stored UUID and re-registers, which
///   updates `last_seen_at` on the server.
/// - Renaming changes only the display name; the UUID never changes.
public final class DeviceIdentityManager: Sendable {
    private let store: any DeviceIdentityStore
    private let registrar: any DeviceRegistrar

    public init(store: any DeviceIdentityStore, registrar: any DeviceRegistrar) {
        self.store = store
        self.registrar = registrar
    }

    /// The stored device UUID, if this Mac has registered before.
    public var deviceID: UUID? { store.loadDeviceID() }

    /// The stored display name, if one was set.
    public var deviceName: String? { store.loadDeviceName() }

    /// Registers this Mac (generating and persisting a UUID on first
    /// launch) and returns the server's record of the device.
    ///
    /// - Parameter defaultName: Display name to use when no name has
    ///   been stored yet — the Mac's local computer name.
    public func ensureRegistered(defaultName: String) async throws -> Device {
        let id: UUID
        if let stored = store.loadDeviceID() {
            id = stored
        } else {
            id = UUID()
            store.saveDeviceID(id)
        }
        let name = store.loadDeviceName() ?? defaultName
        if store.loadDeviceName() == nil {
            store.saveDeviceName(name)
        }
        return try await registrar.register(deviceID: id, name: name, platform: "macos")
    }

    /// Changes the display name and re-registers with the same UUID.
    /// Throws `DeviceIdentityError.notRegistered` when no device UUID
    /// exists yet (call `ensureRegistered` first).
    public func rename(to name: String) async throws -> Device {
        guard let id = store.loadDeviceID() else {
            throw DeviceIdentityError.notRegistered
        }
        store.saveDeviceName(name)
        return try await registrar.register(deviceID: id, name: name, platform: "macos")
    }
}

public enum DeviceIdentityError: Error, Sendable {
    case notRegistered
}

/// `DeviceRegistrar` backed by the real API client.
public final class APIClientDeviceRegistrar: DeviceRegistrar, Sendable {
    private let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    public func register(deviceID: UUID, name: String, platform: String) async throws -> Device {
        try await api.registerDevice(id: deviceID, name: name, platform: platform)
    }
}
