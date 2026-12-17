import Foundation
import XCTest
@testable import ClipboardCore

/// End-to-end tests against a real M1 backend running locally.
///
/// These only run when the environment provides a server; otherwise
/// they print a note and pass without doing anything. Run them with
/// the backend started on this machine only, e.g.:
///
///   cd clipboard-transferer/backend
///   CLIPBOARD_API_TOKEN=<64-hex test token> DATABASE_URL=sqlite:////tmp/clipboard-m2-test.db \
///     uvicorn app.main:app --port 8000
///   CLIPBOARD_M2_INTEGRATION_URL=http://127.0.0.1:8000 \
///   CLIPBOARD_M2_INTEGRATION_TOKEN=<same 64-hex test token> \
///     swift test --filter IntegrationTests
///
/// Never point these at the NAS backend.
final class IntegrationTests: XCTestCase {

    private func liveClient() -> APIClient? {
        let env = ProcessInfo.processInfo.environment
        guard let urlString = env["CLIPBOARD_M2_INTEGRATION_URL"],
              let token = env["CLIPBOARD_M2_INTEGRATION_TOKEN"],
              let url = URL(string: urlString)
        else {
            print("IntegrationTests: skipping — CLIPBOARD_M2_INTEGRATION_URL / CLIPBOARD_M2_INTEGRATION_TOKEN not set")
            return nil
        }
        return APIClient(baseURL: url, tokenProvider: { token })
    }

    func testHealthAndAuthRoundTrip() async throws {
        guard let api = liveClient() else { return }
        let healthy = try await api.health()
        XCTAssertTrue(healthy)

        // A wrong token must be rejected.
        let wrongTokenClient = APIClient(
            baseURL: apiBaseURL(of: api), tokenProvider: { String(repeating: "00", count: 32) }
        )
        do {
            _ = try await wrongTokenClient.listEntries()
            XCTFail("expected unauthorized for a wrong token")
        } catch let error as APIError {
            XCTAssertEqual(error, .unauthorized)
        }

        // Register -> upload -> list -> get -> duplicate retry -> delete.
        let deviceID = UUID()
        let device = try await api.registerDevice(id: deviceID, name: "M2 Integration Mac", platform: "macos")
        XCTAssertEqual(device.id, deviceID)

        let eventID = UUID()
        let upload = EntryUpload(
            id: eventID, deviceId: deviceID, content: "m2 integration hello",
            clientCreatedAt: Date()
        )
        let created = try await api.createEntry(upload)
        XCTAssertEqual(created.id, eventID)
        XCTAssertEqual(created.content, "m2 integration hello")

        // Retrying the same event id returns the stored entry (200).
        let retried = try await api.createEntry(upload)
        XCTAssertEqual(retried.id, eventID)
        XCTAssertEqual(retried.content, "m2 integration hello")

        // The entry shows up in history, newest first.
        let entries = try await api.listEntries(limit: 10)
        XCTAssertTrue(entries.contains(where: { $0.id == eventID }))

        let fetched = try await api.getEntry(id: eventID)
        XCTAssertEqual(fetched.content, "m2 integration hello")

        try await api.deleteEntry(id: eventID)
        do {
            _ = try await api.getEntry(id: eventID)
            XCTFail("expected notFound after delete")
        } catch let error as APIError {
            XCTAssertEqual(error, .notFound)
        }

        // Re-registering the same device updates last_seen, not a new device.
        let reRegistered = try await api.registerDevice(id: deviceID, name: "M2 Integration Mac", platform: "macos")
        XCTAssertEqual(reRegistered.id, deviceID)
        let devices = try await api.listDevices()
        XCTAssertEqual(devices.filter { $0.id == deviceID }.count, 1)
    }

    func testConnectionTestAgainstLiveServer() async throws {
        guard let api = liveClient() else { return }
        let result = await testConnection(api: api)
        XCTAssertEqual(result, .ok)
    }

    func testMonitorUploadsAgainstLiveServer() async throws {
        guard let api = liveClient() else { return }
        let deviceID = UUID()
        _ = try await api.registerDevice(id: deviceID, name: "M2 Monitor Mac", platform: "macos")
        let pasteboard = FakePasteboard()
        let uploader = APIClientEntryUploader(api: api)
        let monitor = ClipboardMonitor(pasteboard: pasteboard, uploader: uploader, deviceID: deviceID)
        pasteboard.simulateUserCopy("monitor integration copy")
        await monitor.tick()
        let entries = try await api.listEntries(limit: 5)
        XCTAssertTrue(
            entries.contains(where: { $0.content == "monitor integration copy" && $0.deviceId == deviceID }),
            "the monitor's upload should appear in server history"
        )
        // Clean up so the shared test server stays tidy.
        for entry in entries where entry.content == "monitor integration copy" {
            try await api.deleteEntry(id: entry.id)
        }
    }

    // APIClient does not expose its base URL; recover it from the
    // integration environment instead (same value the client was built
    // with).
    private func apiBaseURL(of api: APIClient) -> URL {
        URL(string: ProcessInfo.processInfo.environment["CLIPBOARD_M2_INTEGRATION_URL"]!)!
    }
}
