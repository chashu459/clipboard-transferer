import Foundation
import XCTest
@testable import ClipboardCore

final class ClipboardMonitorTests: XCTestCase {
    private let deviceID = UUID(uuidString: "2c7de739-43b6-428c-b134-4197b35381bc")!

    private func makeMonitor(
        pasteboard: FakePasteboard = FakePasteboard(),
        uploader: FakeUploader = FakeUploader()
    ) -> (ClipboardMonitor, FakePasteboard, FakeUploader) {
        let monitor = ClipboardMonitor(
            pasteboard: pasteboard, uploader: uploader, deviceID: deviceID,
            pollInterval: .seconds(60) // tests drive tick() directly
        )
        return (monitor, pasteboard, uploader)
    }

    func testNoUploadWithoutClipboardChange() async {
        let (monitor, _, uploader) = makeMonitor()
        await monitor.tick()
        await monitor.tick()
        XCTAssertTrue(uploader.uploads.isEmpty)
    }

    func testNewCopyUploadsOnce() async {
        let (monitor, pasteboard, uploader) = makeMonitor()
        pasteboard.simulateUserCopy("hello")
        await monitor.tick()
        XCTAssertEqual(uploader.uploads.count, 1)
        XCTAssertEqual(uploader.uploads.first?.content, "hello")
        XCTAssertEqual(uploader.uploads.first?.deviceId, deviceID)
        // Further ticks with no new copy must not re-upload the event.
        await monitor.tick()
        await monitor.tick()
        XCTAssertEqual(uploader.uploads.count, 1)
    }

    func testSecondDistinctCopyUploadsAgain() async {
        let (monitor, pasteboard, uploader) = makeMonitor()
        pasteboard.simulateUserCopy("one")
        await monitor.tick()
        pasteboard.simulateUserCopy("two")
        await monitor.tick()
        XCTAssertEqual(uploader.uploads.count, 2)
        XCTAssertEqual(uploader.uploads.map(\.content), ["one", "two"])
        // The two events have distinct ids (separate copy events).
        XCTAssertNotEqual(uploader.uploads[0].id, uploader.uploads[1].id)
    }

    func testRecopyOfIdenticalTextIsNotANewEvent() async {
        let (monitor, pasteboard, uploader) = makeMonitor()
        pasteboard.simulateUserCopy("same")
        await monitor.tick()
        pasteboard.simulateUserCopy("same")
        await monitor.tick()
        XCTAssertEqual(uploader.uploads.count, 1, "identical text already shared is not re-uploaded")
    }

    func testEmptyAndNonTextClipboardAreIgnored() async {
        let (monitor, pasteboard, uploader) = makeMonitor()
        pasteboard.simulateUserCopy("")
        await monitor.tick()
        pasteboard.simulateUserCopy(nil)
        await monitor.tick()
        XCTAssertTrue(uploader.uploads.isEmpty)
    }

    func testPausedMonitoringUploadsNothing() async {
        let (monitor, pasteboard, uploader) = makeMonitor()
        await monitor.pause()
        pasteboard.simulateUserCopy("while paused")
        await monitor.tick()
        XCTAssertTrue(uploader.uploads.isEmpty)
        // Resuming must not upload what was copied while paused.
        await monitor.resume()
        await monitor.tick()
        XCTAssertTrue(uploader.uploads.isEmpty)
        // But a fresh copy after resume uploads normally.
        pasteboard.simulateUserCopy("after resume")
        await monitor.tick()
        XCTAssertEqual(uploader.uploads.count, 1)
    }

    func testSensitiveCopyIsNotAutoUploaded() async throws {
        let (monitor, pasteboard, uploader) = makeMonitor()
        // e.g. a password copied from a password manager, marked
        // org.nspasteboard.ConcealedType.
        pasteboard.simulateUserCopy("hunter2", sensitive: true)
        await monitor.tick()
        XCTAssertTrue(uploader.uploads.isEmpty)
        // Not picked up on later ticks either.
        await monitor.tick()
        XCTAssertTrue(uploader.uploads.isEmpty)
        // A normal copy afterwards uploads as usual.
        pasteboard.simulateUserCopy("hello")
        await monitor.tick()
        XCTAssertEqual(uploader.uploads.map(\.content), ["hello"])
        // Manual push of sensitive content stays an explicit choice.
        pasteboard.simulateUserCopy("hunter2", sensitive: true)
        try await monitor.pushCurrentClipboard()
        XCTAssertEqual(uploader.uploads.map(\.content), ["hello", "hunter2"])
    }

    func testManualPushUploadsEvenIfIdenticalAndEvenWhenPaused() async throws {
        let (monitor, pasteboard, uploader) = makeMonitor()
        pasteboard.simulateUserCopy("pinned")
        await monitor.tick()
        XCTAssertEqual(uploader.uploads.count, 1)
        await monitor.pause()
        // Manual push is an explicit user action: it works while paused
        // and re-shares the text as a new event.
        try await monitor.pushCurrentClipboard()
        XCTAssertEqual(uploader.uploads.count, 2)
        XCTAssertNotEqual(uploader.uploads[0].id, uploader.uploads[1].id)
        XCTAssertEqual(uploader.uploads[1].content, "pinned")
    }

    func testManualPushWithEmptyClipboardThrows() async {
        let (monitor, _, _) = makeMonitor()
        do {
            try await monitor.pushCurrentClipboard()
            XCTFail("expected emptyClipboard")
        } catch MonitorError.emptyClipboard {
            // expected
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testRetryableFailureRetriesWithSameEventID() async {
        let uploader = FakeUploader()
        uploader.failCount = 1
        uploader.failure = .transport("fake offline")
        let (monitor, pasteboard, _) = makeMonitor(uploader: uploader)
        pasteboard.simulateUserCopy("retry me")
        await monitor.tick()
        XCTAssertTrue(uploader.uploads.isEmpty, "first attempt failed")
        let pendingAfterFailure = await monitor.status.hasPendingUpload
        XCTAssertTrue(pendingAfterFailure)
        await monitor.tick()
        XCTAssertEqual(uploader.uploads.count, 1)
        XCTAssertEqual(uploader.uploads.first?.content, "retry me")
        let pendingAfterRetry = await monitor.status.hasPendingUpload
        XCTAssertFalse(pendingAfterRetry)
    }

    func testNonRetryableFailureIsNotRetried() async {
        let uploader = FakeUploader()
        uploader.failCount = 10
        uploader.failure = .unauthorized
        let (monitor, pasteboard, _) = makeMonitor(uploader: uploader)
        pasteboard.simulateUserCopy("bad token")
        await monitor.tick()
        await monitor.tick()
        await monitor.tick()
        // Only one attempt: a 401 will fail the same way every time.
        let status = await monitor.status
        XCTAssertEqual(status.lastErrorMessage?.contains("401") ?? false, true)
        XCTAssertFalse(status.hasPendingUpload)
    }

    func testExplicitRemoteCopyWritesOnceAndIsNotReUploaded() async {
        let (monitor, pasteboard, uploader) = makeMonitor()
        let entry = Entry(
            id: UUID(), deviceId: UUID(), content: "from another mac",
            clientCreatedAt: Date(), serverReceivedAt: Date()
        )
        await monitor.copyRemoteEntry(entry)
        XCTAssertEqual(pasteboard.writeCount, 1)
        XCTAssertEqual(pasteboard.plainText(), "from another mac")
        // The monitor's own write must not be uploaded back.
        await monitor.tick()
        await monitor.tick()
        XCTAssertTrue(uploader.uploads.isEmpty)
    }

    func testMonitoringNeverWritesToThePasteboard() async {
        let (monitor, pasteboard, _) = makeMonitor()
        pasteboard.simulateUserCopy("just watching")
        await monitor.tick()
        await monitor.tick()
        XCTAssertEqual(pasteboard.writeCount, 0, "monitoring only reads")
    }

    func testStartStopLifecycle() async {
        let (monitor, _, _) = makeMonitor()
        let runningInitially = await monitor.isRunning
        XCTAssertFalse(runningInitially)
        await monitor.start()
        let runningAfterStart = await monitor.isRunning
        XCTAssertTrue(runningAfterStart)
        await monitor.start() // idempotent
        let runningAfterSecondStart = await monitor.isRunning
        XCTAssertTrue(runningAfterSecondStart)
        await monitor.stop()
        let runningAfterStop = await monitor.isRunning
        XCTAssertFalse(runningAfterStop)
        await monitor.stop() // idempotent
        let runningAfterSecondStop = await monitor.isRunning
        XCTAssertFalse(runningAfterSecondStop)
    }
}
