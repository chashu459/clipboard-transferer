import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import ClipboardCore

final class APIClientTests: XCTestCase {

    // MARK: - Request construction

    func testHealthUsesGETWithoutAuth() async throws {
        let transport = FakeTransport(json: #"{"status":"ok"}"#)
        let client = makeClient(transport: transport)
        let healthy = try await client.health()
        XCTAssertTrue(healthy)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/health")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }

    func testRegisterDeviceSendsBearerAuthAndJSONBody() async throws {
        let transport = FakeTransport(json: deviceJSON, status: 201)
        let client = makeClient(transport: transport)
        let id = UUID(uuidString: "2c7de739-43b6-428c-b134-4197b35381bc")!
        let device = try await client.registerDevice(id: id, name: "MacBook", platform: "macos")
        XCTAssertEqual(device.id, id)
        XCTAssertEqual(device.name, "MacBook")
        XCTAssertEqual(device.platform, "macos")
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/v1/devices")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        let body = try XCTUnwrap(request.httpBody)
        let decoded = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        XCTAssertEqual(decoded?["id"] as? String, id.uuidString)
        XCTAssertEqual(decoded?["name"] as? String, "MacBook")
        XCTAssertEqual(decoded?["platform"] as? String, "macos")
    }

    func testListEntriesPassesLimitAndOffsetAsQuery() async throws {
        let transport = FakeTransport(json: "[\(entryJSON)]")
        let client = makeClient(transport: transport)
        let entries = try await client.listEntries(limit: 25, offset: 50)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].content, "hello from mac")
        let url = try XCTUnwrap(transport.requests.first?.url)
        XCTAssertEqual(url.path, "/v1/entries")
        XCTAssertTrue(url.query?.contains("limit=25") == true)
        XCTAssertTrue(url.query?.contains("offset=50") == true)
    }

    func testCreateEntryEncodesTimestampWithTimezone() async throws {
        let transport = FakeTransport(json: entryJSON, status: 201)
        let client = makeClient(transport: transport)
        let upload = EntryUpload(
            id: UUID(), deviceId: UUID(), content: "hi",
            clientCreatedAt: Date(timeIntervalSince1970: 1_765_000_000)
        )
        _ = try await client.createEntry(upload)
        let body = try XCTUnwrap(transport.requests.first?.httpBody)
        let decoded = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        let timestamp = try XCTUnwrap(decoded?["client_created_at"] as? String)
        // Timezone-aware, `Z`-suffixed, whole seconds — retrying the same
        // event re-encodes identically, which the backend idempotency
        // comparison relies on.
        XCTAssertTrue(timestamp.hasSuffix("Z"), timestamp)
        XCTAssertFalse(timestamp.contains("."), timestamp)
        XCTAssertEqual(
            try XCTUnwrap(FlexibleISO8601.decode(timestamp)),
            upload.clientCreatedAt
        )
    }

    func testAuthenticatedCallWithoutTokenThrowsBeforeAnyRequest() async {
        let transport = FakeTransport(json: "[]")
        let client = makeClient(token: nil, transport: transport)
        do {
            _ = try await client.listEntries()
            XCTFail("expected missingToken")
        } catch let error as APIError {
            XCTAssertEqual(error, .missingToken)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        XCTAssertTrue(transport.requests.isEmpty, "no request should have been sent")
    }

    // MARK: - Error mapping

    func testErrorMapping() async {
        let cases: [(status: Int, expected: APIError)] = [
            (401, .unauthorized),
            (404, .notFound),
            (409, .conflict(detail: "entry id already exists with different device, content, or timestamp")),
            (400, .invalidRequest(detail: "unknown device_id")),
            (422, .invalidRequest(detail: "client_created_at must include a timezone offset")),
            (413, .tooLarge(detail: "content exceeds 102400 bytes")),
            (503, .unavailable(detail: "database is busy, retry the upload")),
            (500, .serverError(status: 500, detail: "boom")),
        ]
        for (status, expected) in cases {
            let detail = #"{"detail":"\#(expectedDetail(for: expected))"}"#
            let transport = FakeTransport(json: detail, status: status)
            let client = makeClient(transport: transport)
            do {
                _ = try await client.listEntries()
                XCTFail("expected an error for status \(status)")
            } catch let error as APIError {
                XCTAssertEqual(error, expected, "status \(status)")
            } catch {
                XCTFail("unexpected error for status \(status): \(error)")
            }
        }
    }

    private func expectedDetail(for error: APIError) -> String {
        switch error {
        case .conflict(let d), .invalidRequest(let d), .tooLarge(let d), .unavailable(let d):
            return d ?? ""
        case .serverError(_, let d):
            return d ?? ""
        default:
            return ""
        }
    }

    func testTransportFailureBecomesTransportError() async {
        struct Boom: Error {}
        final class ThrowingTransport: HTTPTransport, @unchecked Sendable {
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw Boom() }
        }
        let client = APIClient(
            baseURL: URL(string: "https://nas.example.ts.net")!,
            tokenProvider: { "test-token" },
            transport: ThrowingTransport()
        )
        do {
            _ = try await client.health()
            XCTFail("expected a transport error")
        } catch let error as APIError {
            if case .transport = error { /* expected */ } else {
                XCTFail("expected .transport, got \(error)")
            }
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testUndecodableBodyBecomesDecodingError() async {
        let transport = FakeTransport(json: "not json at all")
        let client = makeClient(transport: transport)
        do {
            _ = try await client.listEntries()
            XCTFail("expected a decoding error")
        } catch let error as APIError {
            if case .decoding = error { /* expected */ } else {
                XCTFail("expected .decoding, got \(error)")
            }
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    // MARK: - Timestamps

    func testDecodesFractionalSecondTimestamps() throws {
        // The server returns microseconds (e.g. ...03.418476Z).
        let decoder = makeJSONDecoder()
        let entry = try decoder.decode(Entry.self, from: Data(entryJSON.utf8))
        XCTAssertEqual(entry.content, "hello from mac")
        let expected = FlexibleISO8601.decode("2026-12-10T12:13:03.418476Z")
        XCTAssertEqual(entry.serverReceivedAt, expected)
    }

    func testEntryPathsUseLowercaseUUIDs() async throws {
        // The backend stores UUIDs lowercase and looks them up with a
        // case-sensitive string comparison; an uppercase id 404s.
        let transport = FakeTransport(json: entryJSON)
        let client = makeClient(transport: transport)
        let id = UUID(uuidString: "680BD619-39A5-4070-9EAF-EFB853E9640A")!
        _ = try await client.getEntry(id: id)
        XCTAssertEqual(
            transport.requests.first?.url?.path,
            "/v1/entries/680bd619-39a5-4070-9eaf-efb853e9640a"
        )
    }

    func testEntryWithoutPinnedFieldDecodesAsUnpinned() throws {
        // entryJSON predates the pinned field (old backend shape).
        let entry = try makeJSONDecoder().decode(Entry.self, from: Data(entryJSON.utf8))
        XCTAssertFalse(entry.pinned)
    }

    func testSetPinnedSendsPatchWithBody() async throws {
        let pinnedJSON = entryJSON.replacingOccurrences(
            of: "\"server_received_at\"",
            with: "\"pinned\":true,\"server_received_at\""
        )
        let transport = FakeTransport(json: pinnedJSON)
        let client = makeClient(transport: transport)
        let id = UUID(uuidString: "680BD619-39A5-4070-9EAF-EFB853E9640A")!
        let entry = try await client.setPinned(id: id, pinned: true)
        XCTAssertTrue(entry.pinned)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertEqual(request.url?.path, "/v1/entries/680bd619-39a5-4070-9eaf-efb853e9640a")
        let body = try XCTUnwrap(request.httpBody)
        let decoded = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        XCTAssertEqual(decoded?["pinned"] as? Bool, true)
    }

    func testDeleteEntryExpects204() async throws {
        let transport = FakeTransport(json: "", status: 204)
        let client = makeClient(transport: transport)
        try await client.deleteEntry(id: UUID())
        XCTAssertEqual(transport.requests.first?.httpMethod, "DELETE")
    }
}
