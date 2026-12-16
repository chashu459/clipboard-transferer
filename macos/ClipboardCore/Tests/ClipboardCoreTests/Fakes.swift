import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import ClipboardCore

/// Records requests and returns canned responses. The handler receives
/// each request and returns `(body, statusCode)`.
final class FakeTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var requests: [URLRequest] = []
    var handler: (URLRequest) -> (Data, Int)

    init(handler: @escaping (URLRequest) -> (Data, Int)) {
        self.handler = handler
    }

    /// Convenience: always return the same JSON body and status.
    convenience init(json: String, status: Int = 200) {
        self.init(handler: { _ in (Data(json.utf8), status) })
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { requests.append(request) }
        let (data, status) = handler(request)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (data, response)
    }
}

/// A pasteboard stand-in. `simulateUserCopy` mimics a user pressing
/// Cmd-C in another app; `writePlainText` is what the monitor's
/// explicit-copy action calls. Both bump `changeCount`, like the real
/// pasteboard.
final class FakePasteboard: Pasteboard, @unchecked Sendable {
    private(set) var changeCount = 0
    private(set) var text: String?
    private(set) var writeCount = 0
    var isSensitiveOrTransient = false

    init(text: String? = nil) {
        self.text = text
    }

    func simulateUserCopy(_ newText: String?, sensitive: Bool = false) {
        text = newText
        isSensitiveOrTransient = sensitive
        changeCount += 1
    }

    func plainText() -> String? { text }

    @discardableResult
    func writePlainText(_ text: String) -> Bool {
        self.text = text
        changeCount += 1
        writeCount += 1
        return true
    }
}

/// Records uploads. Can be told to fail the next `failCount` uploads
/// with a given error, to exercise retry behaviour.
final class FakeUploader: EntryUploader, @unchecked Sendable {
    private(set) var uploads: [EntryUpload] = []
    var failCount = 0
    /// When set, upload returns this entry instead of echoing the
    /// upload (simulates the backend's duplicate response).
    var cannedEntry: Entry?
    var failure: APIError = .transport("fake offline")

    func upload(_ upload: EntryUpload) async throws -> Entry {
        if failCount > 0 {
            failCount -= 1
            throw failure
        }
        uploads.append(upload)
        if let cannedEntry { return cannedEntry }
        return Entry(
            id: upload.id, deviceId: upload.deviceId, content: upload.content,
            clientCreatedAt: upload.clientCreatedAt, serverReceivedAt: Date()
        )
    }
}

final class FakeDeviceStore: DeviceIdentityStore, @unchecked Sendable {
    private var deviceID: UUID?
    private var deviceName: String?

    func loadDeviceID() -> UUID? { deviceID }
    func saveDeviceID(_ id: UUID) { deviceID = id }
    func loadDeviceName() -> String? { deviceName }
    func saveDeviceName(_ name: String) { deviceName = name }
}

final class FakeRegistrar: DeviceRegistrar, @unchecked Sendable {
    private(set) var registrations: [(id: UUID, name: String, platform: String)] = []
    var stubbedDevice: Device?

    func register(deviceID: UUID, name: String, platform: String) async throws -> Device {
        registrations.append((deviceID, name, platform))
        if let stubbedDevice { return stubbedDevice }
        let now = Date()
        return Device(id: deviceID, name: name, platform: platform, registeredAt: now, lastSeenAt: now)
    }
}

/// Builds an `APIClient` wired to a `FakeTransport`, with a token.
func makeClient(
    baseURL: String = "https://nas.example.ts.net",
    token: String? = "test-token",
    transport: FakeTransport
) -> APIClient {
    APIClient(baseURL: URL(string: baseURL)!, tokenProvider: { token }, transport: transport)
}

let entryJSON = """
    {"id":"680bd619-39a5-4070-9eaf-efb853e9640a","device_id":"2c7de739-43b6-428c-b134-4197b35381bc","content":"hello from mac","client_created_at":"2026-12-10T12:13:03Z","server_received_at":"2026-12-10T12:13:03.418476Z"}
    """

let deviceJSON = """
    {"id":"2c7de739-43b6-428c-b134-4197b35381bc","name":"MacBook","platform":"macos","registered_at":"2026-12-10T12:13:03.346887Z","last_seen_at":"2026-12-10T12:13:03.346887Z"}
    """
