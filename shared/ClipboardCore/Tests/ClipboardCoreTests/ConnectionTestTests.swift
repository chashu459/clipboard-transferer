import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import ClipboardCore

final class ConnectionTestTests: XCTestCase {

    func testOkWhenHealthAndAuthBothSucceed() async {
        let transport = FakeTransport(handler: { request in
            if request.url?.path == "/health" { return (Data(#"{"status":"ok"}"#.utf8), 200) }
            return (Data("[]".utf8), 200)
        })
        let result = await testConnection(api: makeClient(transport: transport))
        XCTAssertEqual(result, .ok)
    }

    func testUnreachableWhenHealthFailsToConnect() async {
        struct Offline: Error {}
        final class ThrowingTransport: HTTPTransport, @unchecked Sendable {
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw Offline() }
        }
        let api = APIClient(
            baseURL: URL(string: "https://nas.example.ts.net")!,
            tokenProvider: { "test-token" },
            transport: ThrowingTransport()
        )
        let result = await testConnection(api: api)
        if case .unreachable = result { /* expected */ } else {
            XCTFail("expected .unreachable, got \(result)")
        }
    }

    func testUnauthorizedWhenTokenIsRejected() async {
        let transport = FakeTransport(handler: { request in
            if request.url?.path == "/health" { return (Data(#"{"status":"ok"}"#.utf8), 200) }
            return (Data(#"{"detail":"unauthorized"}"#.utf8), 401)
        })
        let result = await testConnection(api: makeClient(transport: transport))
        XCTAssertEqual(result, .unauthorized)
    }

    func testMissingTokenReportedAsConfigurationProblem() async {
        let transport = FakeTransport(handler: { request in
            if request.url?.path == "/health" { return (Data(#"{"status":"ok"}"#.utf8), 200) }
            return (Data("[]".utf8), 200)
        })
        let result = await testConnection(api: makeClient(token: nil, transport: transport))
        if case .invalidConfiguration = result { /* expected */ } else {
            XCTFail("expected .invalidConfiguration, got \(result)")
        }
    }

    func testHealthReturningNonOkIsAServerError() async {
        let transport = FakeTransport(json: #"{"status":"degraded"}"#)
        let result = await testConnection(api: makeClient(transport: transport))
        if case .serverError = result { /* expected */ } else {
            XCTFail("expected .serverError, got \(result)")
        }
    }

    func testServerErrorOnHealth() async {
        let transport = FakeTransport(json: #"{"detail":"boom"}"#, status: 500)
        let result = await testConnection(api: makeClient(transport: transport))
        XCTAssertEqual(result, .serverError(status: 500, detail: "boom"))
    }
}
