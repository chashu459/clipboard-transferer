import Foundation
import XCTest
@testable import ClipboardCore

final class HistoryServiceTests: XCTestCase {

    private func entryJSON(id: String, deviceID: String, content: String) -> String {
        """
        {"id":"\(id)","device_id":"\(deviceID)","content":"\(content)","client_created_at":"2026-12-10T12:13:03Z","server_received_at":"2026-12-10T12:13:03.418476Z"}
        """
    }

    func testFetchPageResolvesDeviceNames() async throws {
        let deviceA = "2c7de739-43b6-428c-b134-4197b35381bc"
        let deviceB = "11111111-1111-1111-1111-111111111111"
        let transport = FakeTransport(handler: { request in
            if request.url?.path == "/v1/devices" {
                let devices = """
                    [{"id":"\(deviceA)","name":"MacBook","platform":"macos","registered_at":"2026-12-10T12:13:03Z","last_seen_at":"2026-12-10T12:13:03Z"},\
                     {"id":"\(deviceB)","name":"iPhone","platform":"ios","registered_at":"2026-12-10T12:13:03Z","last_seen_at":"2026-12-10T12:13:03Z"}]
                    """
                return (Data(devices.utf8), 200)
            }
            let entries = "[\(self.entryJSON(id: "aaaaaaaa-0000-4000-8000-000000000001", deviceID: deviceA, content: "from mac")),\(self.entryJSON(id: "aaaaaaaa-0000-4000-8000-000000000002", deviceID: deviceB, content: "from phone"))]"
            return (Data(entries.utf8), 200)
        })
        let service = HistoryService(api: makeClient(transport: transport))
        let page = try await service.fetchPage(limit: 50, offset: 0)
        XCTAssertEqual(page.count, 2)
        XCTAssertEqual(page[0].deviceName, "MacBook")
        XCTAssertEqual(page[1].deviceName, "iPhone")
        XCTAssertEqual(page[0].entry.content, "from mac")
    }

    func testFetchPageWithUnknownDeviceHasNilName() async throws {
        let transport = FakeTransport(handler: { request in
            if request.url?.path == "/v1/devices" { return (Data("[]".utf8), 200) }
            return (Data("[\(self.entryJSON(id: "aaaaaaaa-0000-4000-8000-000000000001", deviceID: "2c7de739-43b6-428c-b134-4197b35381bc", content: "orphan"))]".utf8), 200)
        })
        let service = HistoryService(api: makeClient(transport: transport))
        let page = try await service.fetchPage()
        XCTAssertEqual(page.count, 1)
        XCTAssertNil(page[0].deviceName)
    }

    func testFetchUpToPagesThroughResults() async throws {
        // 5 entries total; page size 2 -> offsets 0, 2, 4 (last page short).
        let deviceID = "2c7de739-43b6-428c-b134-4197b35381bc"
        var offsetsSeen: [Int] = []
        let transport = FakeTransport(handler: { request in
            if request.url?.path == "/v1/devices" { return (Data("[]".utf8), 200) }
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            let offset = Int(query.queryItems?.first(where: { $0.name == "offset" })?.value ?? "0") ?? 0
            offsetsSeen.append(offset)
            let remaining = 5 - offset
            let count = min(2, remaining)
            let entries = (0..<count).map { i in
                self.entryJSON(
                    id: String(format: "aaaaaaaa-0000-4000-8000-%012d", offset + i),
                    deviceID: deviceID, content: "entry \(offset + i)"
                )
            }.joined(separator: ",")
            return (Data("[\(entries)]".utf8), 200)
        })
        let service = HistoryService(api: makeClient(transport: transport))
        let all = try await service.fetchUpTo(5, pageSize: 2)
        XCTAssertEqual(all.count, 5)
        XCTAssertEqual(all.map(\.entry.content), ["entry 0", "entry 1", "entry 2", "entry 3", "entry 4"])
        XCTAssertEqual(offsetsSeen, [0, 2, 4])
    }

    func testFetchUpToStopsOnShortPage() async throws {
        let transport = FakeTransport(handler: { request in
            if request.url?.path == "/v1/devices" { return (Data("[]".utf8), 200) }
            // Only 1 entry exists although the page size is 50.
            return (Data("[\(self.entryJSON(id: "aaaaaaaa-0000-4000-8000-000000000001", deviceID: "2c7de739-43b6-428c-b134-4197b35381bc", content: "only"))]".utf8), 200)
        })
        let service = HistoryService(api: makeClient(transport: transport))
        let all = try await service.fetchUpTo(50, pageSize: 50)
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(transport.requests.filter { $0.url?.path == "/v1/entries" }.count, 1)
    }

    func testEmptyHistoryReturnsEmpty() async throws {
        let transport = FakeTransport(handler: { _ in (Data("[]".utf8), 200) })
        let service = HistoryService(api: makeClient(transport: transport))
        let page = try await service.fetchPage()
        XCTAssertTrue(page.isEmpty)
    }

    func testHistoryErrorPropagates() async {
        let transport = FakeTransport(json: #"{"detail":"unauthorized"}"#, status: 401)
        let service = HistoryService(api: makeClient(transport: transport))
        do {
            _ = try await service.fetchPage()
            XCTFail("expected unauthorized")
        } catch let error as APIError {
            XCTAssertEqual(error, .unauthorized)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testRefreshingHistoryDoesNotTouchThePasteboard() async throws {
        // The history path and the monitor share one fake pasteboard.
        // A refresh must not write to it, and the monitor must not
        // upload anything as a result of the refresh.
        let pasteboard = FakePasteboard(text: "untouched")
        let uploader = FakeUploader()
        let monitor = ClipboardMonitor(pasteboard: pasteboard, uploader: uploader, deviceID: UUID())
        let transport = FakeTransport(handler: { _ in (Data("[]".utf8), 200) })
        let service = HistoryService(api: makeClient(transport: transport))
        _ = try await service.fetchPage()
        await monitor.tick()
        XCTAssertEqual(pasteboard.writeCount, 0, "refresh must not write to the clipboard")
        XCTAssertTrue(uploader.uploads.isEmpty, "refresh must not trigger an upload")
    }
}
