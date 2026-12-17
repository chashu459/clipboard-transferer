import Foundation
import XCTest
@testable import ClipboardCore

final class TokenStoreTests: XCTestCase {

    func testSaveLoadDeleteRoundTrip() throws {
        let store = InMemoryTokenStore()
        XCTAssertNil(store.loadToken())
        try store.saveToken("abc123")
        XCTAssertEqual(store.loadToken(), "abc123")
        try store.saveToken("rotated")
        XCTAssertEqual(store.loadToken(), "rotated")
        try store.deleteToken()
        XCTAssertNil(store.loadToken())
    }

    func testTokenStoreIsSeparateFromSettings() {
        // The token must never be part of the settings struct that gets
        // persisted to UserDefaults: settings carry no token field.
        let settings = ClientSettings(serverBaseURL: "https://nas.example.ts.net", monitoringEnabled: true)
        let encoded = try? makeJSONEncoder().encode(settings)
        let json = String(data: encoded ?? Data(), encoding: .utf8) ?? ""
        XCTAssertFalse(json.lowercased().contains("token"), "settings must not contain a token: \(json)")
    }
}

final class SettingsTests: XCTestCase {

    func testNormalizedBaseURL() {
        XCTAssertEqual(
            ClientSettings(serverBaseURL: "https://nas.example.ts.net").normalizedBaseURL()?.absoluteString,
            "https://nas.example.ts.net"
        )
        // Trailing slash is tolerated.
        XCTAssertEqual(
            ClientSettings(serverBaseURL: "https://nas.example.ts.net/").normalizedBaseURL()?.absoluteString,
            "https://nas.example.ts.net"
        )
        // Whitespace is trimmed.
        XCTAssertEqual(
            ClientSettings(serverBaseURL: "  https://nas.example.ts.net  ").normalizedBaseURL()?.absoluteString,
            "https://nas.example.ts.net"
        )
    }

    func testPlainHTTPBaseURLsAreRejected() {
        // The Bearer token and clipboard contents must never travel
        // unencrypted; only https is accepted (M4 decision).
        for bad in ["http://127.0.0.1:8000", "http://nas.example.ts.net"] {
            XCTAssertNil(
                ClientSettings(serverBaseURL: bad).normalizedBaseURL(),
                "\(bad) should be rejected"
            )
            XCTAssertFalse(ClientSettings(serverBaseURL: bad).isConfigured)
        }
    }

    func testInvalidBaseURLsAreRejected() {
        for bad in ["", "   ", "not a url", "ftp://example.com", "example.com", "https://"] {
            XCTAssertNil(
                ClientSettings(serverBaseURL: bad).normalizedBaseURL(),
                "\(bad) should be rejected"
            )
        }
    }

    func testIsConfiguredRequiresValidURL() {
        XCTAssertTrue(ClientSettings(serverBaseURL: "https://nas.example.ts.net").isConfigured)
        XCTAssertFalse(ClientSettings(serverBaseURL: "").isConfigured)
        XCTAssertFalse(ClientSettings(serverBaseURL: "garbage").isConfigured)
    }

    func testInMemorySettingsStoreRoundTrip() {
        let store = InMemorySettingsStore()
        XCTAssertNil(store.load())
        let settings = ClientSettings(serverBaseURL: "https://nas.example.ts.net", monitoringEnabled: false, deviceName: "Work Mac")
        store.save(settings)
        XCTAssertEqual(store.load(), settings)
    }

    func testSettingsRoundTripThroughJSON() throws {
        let settings = ClientSettings(serverBaseURL: "https://nas.example.ts.net", monitoringEnabled: true, deviceName: "MacBook")
        let data = try makeJSONEncoder().encode(settings)
        let decoded = try makeJSONDecoder().decode(ClientSettings.self, from: data)
        XCTAssertEqual(decoded, settings)
    }
}
