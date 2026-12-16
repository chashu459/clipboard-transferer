import Foundation
import XCTest
@testable import ClipboardCore

/// The iOS client's explicit push/copy actions (M4). These tests use
/// fakes for the pasteboard and uploader; UIKit pasteboard behaviour
/// itself is verified manually on device (see ios/README.md).
final class ManualClipboardTests: XCTestCase {

    private func makeService(
        pasteboard: FakePasteboard = FakePasteboard(),
        uploader: FakeUploader = FakeUploader()
    ) -> (ManualClipboardService, FakePasteboard, FakeUploader) {
        let service = ManualClipboardService(
            pasteboard: pasteboard, uploader: uploader, deviceID: UUID()
        )
        return (service, pasteboard, uploader)
    }

    func testPushUploadsHandedOverText() async throws {
        let (service, pasteboard, uploader) = makeService()
        let result = try await service.push(text: "from iphone")
        XCTAssertEqual(uploader.uploads.map(\.content), ["from iphone"])
        XCTAssertEqual(result.entry.content, "from iphone")
        XCTAssertFalse(result.isDuplicate)
        // Handed-over text (UIPasteControl) must not read or write the
        // pasteboard itself.
        XCTAssertEqual(pasteboard.writeCount, 0)
    }

    func testPushEmptyTextThrowsAndUploadsNothing() async {
        let (service, _, uploader) = makeService()
        do {
            _ = try await service.push(text: "")
            XCTFail("expected emptyClipboard")
        } catch ManualClipboardError.emptyClipboard {
            // expected
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        XCTAssertTrue(uploader.uploads.isEmpty)
    }

    func testEachPushIsADistinctEventEvenForIdenticalContent() async throws {
        let (service, _, uploader) = makeService()
        _ = try await service.push(text: "same")
        _ = try await service.push(text: "same")
        XCTAssertEqual(uploader.uploads.count, 2)
        XCTAssertNotEqual(uploader.uploads[0].id, uploader.uploads[1].id)
    }

    func testDuplicateResponseIsFlagged() async throws {
        let uploader = FakeUploader()
        uploader.cannedEntry = Entry(
            id: UUID(), deviceId: UUID(), content: "same",
            clientCreatedAt: Date(), serverReceivedAt: Date()
        )
        let (service, _, _) = makeService(uploader: uploader)
        let result = try await service.push(text: "same")
        XCTAssertTrue(result.isDuplicate)
    }

    func testPushCurrentClipboardReadsPasteboardExplicitly() async throws {
        let pasteboard = FakePasteboard(text: "current clip")
        let (service, _, uploader) = makeService(pasteboard: pasteboard)
        _ = try await service.pushCurrentClipboard()
        XCTAssertEqual(uploader.uploads.map(\.content), ["current clip"])
    }

    func testPushCurrentClipboardWithEmptyPasteboardThrows() async {
        for text in [nil, ""] as [String?] {
            let (service, _, uploader) = makeService(pasteboard: FakePasteboard(text: text))
            do {
                _ = try await service.pushCurrentClipboard()
                XCTFail("expected emptyClipboard for \(String(describing: text))")
            } catch ManualClipboardError.emptyClipboard {
                // expected
            } catch {
                XCTFail("unexpected error: \(error)")
            }
            XCTAssertTrue(uploader.uploads.isEmpty)
        }
    }

    func testPushFailurePropagatesAndNextPushIsANewEvent() async throws {
        let uploader = FakeUploader()
        uploader.failCount = 1
        uploader.failure = .unauthorized
        let (service, _, _) = makeService(uploader: uploader)
        do {
            _ = try await service.push(text: "secret-ish")
            XCTFail("expected unauthorized")
        } catch APIError.unauthorized {
            // expected; no retry queue in M4
        }
        // Pushing again is a new explicit action and a new event.
        _ = try await service.push(text: "secret-ish")
        XCTAssertEqual(uploader.uploads.count, 1)
    }

    func testExplicitCopyWritesOnceAndUploadsNothing() throws {
        let (service, pasteboard, uploader) = makeService()
        let entry = Entry(
            id: UUID(), deviceId: UUID(), content: "remote clip",
            clientCreatedAt: Date(), serverReceivedAt: Date()
        )
        try service.copyRemoteEntry(entry)
        XCTAssertEqual(pasteboard.text, "remote clip")
        XCTAssertEqual(pasteboard.writeCount, 1)
        XCTAssertTrue(uploader.uploads.isEmpty, "copying must not re-upload")
    }
}
