import Foundation
import XCTest
@testable import ClipboardCore

final class DeviceIdentityTests: XCTestCase {

    func testFirstLaunchGeneratesAndPersistsUUID() async throws {
        let store = FakeDeviceStore()
        let registrar = FakeRegistrar()
        let manager = DeviceIdentityManager(store: store, registrar: registrar)
        let device = try await manager.ensureRegistered(defaultName: "My Mac")
        XCTAssertEqual(device.name, "My Mac")
        XCTAssertEqual(device.platform, "macos")
        XCTAssertEqual(store.loadDeviceID(), device.id)
        XCTAssertEqual(store.loadDeviceName(), "My Mac")
        XCTAssertEqual(registrar.registrations.count, 1)
        XCTAssertEqual(registrar.registrations[0].platform, "macos")
    }

    func testLaterLaunchesReuseTheSameUUID() async throws {
        let store = FakeDeviceStore()
        let registrar = FakeRegistrar()
        let manager = DeviceIdentityManager(store: store, registrar: registrar)
        let first = try await manager.ensureRegistered(defaultName: "My Mac")
        let second = try await manager.ensureRegistered(defaultName: "My Mac")
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(registrar.registrations.count, 2)
        XCTAssertTrue(registrar.registrations.allSatisfy { $0.id == first.id })
    }

    func testRenameKeepsTheUUID() async throws {
        let store = FakeDeviceStore()
        let registrar = FakeRegistrar()
        let manager = DeviceIdentityManager(store: store, registrar: registrar)
        let original = try await manager.ensureRegistered(defaultName: "My Mac")
        let renamed = try await manager.rename(to: "Work MacBook")
        XCTAssertEqual(renamed.id, original.id)
        XCTAssertEqual(renamed.name, "Work MacBook")
        XCTAssertEqual(store.loadDeviceName(), "Work MacBook")
        XCTAssertEqual(store.loadDeviceID(), original.id)
    }

    func testRenameBeforeRegistrationThrows() async {
        let manager = DeviceIdentityManager(store: FakeDeviceStore(), registrar: FakeRegistrar())
        do {
            _ = try await manager.rename(to: "Nope")
            XCTFail("expected notRegistered")
        } catch DeviceIdentityError.notRegistered {
            // expected
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testStoredNameWinsOverDefaultName() async throws {
        let store = FakeDeviceStore()
        store.saveDeviceName("Custom Name")
        let registrar = FakeRegistrar()
        let manager = DeviceIdentityManager(store: store, registrar: registrar)
        let device = try await manager.ensureRegistered(defaultName: "My Mac")
        XCTAssertEqual(device.name, "Custom Name")
    }

    func testIOSPlatformIsRegisteredAndKeptOnRename() async throws {
        let store = FakeDeviceStore()
        let registrar = FakeRegistrar()
        let manager = DeviceIdentityManager(store: store, registrar: registrar, platform: "ios")
        let device = try await manager.ensureRegistered(defaultName: "iPhone")
        XCTAssertEqual(device.platform, "ios")
        XCTAssertEqual(registrar.registrations[0].platform, "ios")
        // Renaming re-registers with the same UUID and platform.
        let renamed = try await manager.rename(to: "Chashu's iPhone")
        XCTAssertEqual(renamed.id, device.id)
        XCTAssertEqual(registrar.registrations[1].platform, "ios")
        XCTAssertEqual(registrar.registrations[1].id, device.id)
    }
}
