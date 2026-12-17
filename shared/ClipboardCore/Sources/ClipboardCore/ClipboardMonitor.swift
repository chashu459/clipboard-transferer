import Foundation

/// Uploads one clipboard event to the server. The real implementation
/// wraps `APIClient.createEntry`; tests substitute a fake that records
/// calls and can be made to fail.
public protocol EntryUploader: Sendable {
    func upload(_ upload: EntryUpload) async throws -> Entry
}

/// `EntryUploader` backed by the real API client.
public final class APIClientEntryUploader: EntryUploader, Sendable {
    private let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    public func upload(_ upload: EntryUpload) async throws -> Entry {
        try await api.createEntry(upload)
    }
}

/// Snapshot of the monitor's state for the UI. Contains no clipboard
/// content and no token.
public struct MonitorStatus: Sendable, Equatable {
    public var isRunning: Bool
    public var isPaused: Bool
    public var lastUploadAt: Date?
    public var hasPendingUpload: Bool
    /// Human-readable description of the last failure, if any.
    public var lastErrorMessage: String?

    public init(
        isRunning: Bool = false,
        isPaused: Bool = false,
        lastUploadAt: Date? = nil,
        hasPendingUpload: Bool = false,
        lastErrorMessage: String? = nil
    ) {
        self.isRunning = isRunning
        self.isPaused = isPaused
        self.lastUploadAt = lastUploadAt
        self.hasPendingUpload = hasPendingUpload
        self.lastErrorMessage = lastErrorMessage
    }
}

public enum MonitorError: Error, Sendable {
    case emptyClipboard
    case pasteboardWriteFailed
    case notRunning
}

/// Watches the local pasteboard and uploads new plain-text copies.
///
/// Central rule: local clipboard changes may upload automatically;
/// remote content is never written to the pasteboard except by the
/// explicit `copyRemoteEntry` action.
///
/// How it works:
/// - Polls `pasteboard.changeCount` (about every 400 ms by default).
///   Content is read only when the count changed.
/// - A new event is uploaded only when the text is non-empty and
///   differs from the last uploaded text. Polling the same event again
///   never re-uploads it, and the monitor never writes to the
///   pasteboard while monitoring, so it cannot trigger itself.
/// - Each event gets a fresh UUID. If an upload fails with a retryable
///   error (network failure, server 503), the same event — same UUID,
///   same timestamp — is retried on the next tick, so the backend's
///   idempotency returns the stored entry instead of a duplicate.
///   There is no persistent offline queue in M2: if a newer copy
///   arrives while an upload is pending, the pending event is dropped
///   (deferred to M3).
/// - While paused, the monitor keeps its baseline up to date and
///   uploads nothing, so copies made while paused are not uploaded
///   retroactively on resume.
/// - `pushCurrentClipboard` is an explicit user action: it uploads the
///   current text even if it equals the last uploaded text, and works
///   while paused.
/// - `copyRemoteEntry` performs one normal pasteboard write and then
///   moves the baseline past it, so the monitor does not re-upload its
///   own write.
public actor ClipboardMonitor {
    private let pasteboard: any Pasteboard
    private let uploader: any EntryUploader
    private let deviceID: UUID
    private let pollInterval: Duration

    private var lastChangeCount: Int
    private var lastUploadedText: String?
    private var pendingUpload: EntryUpload?
    private var lastUploadAt: Date?
    private var lastError: APIError?
    private var lastErrorMessage: String?
    private var paused = false
    private var pollTask: Task<Void, Never>?

    public init(
        pasteboard: any Pasteboard,
        uploader: any EntryUploader,
        deviceID: UUID,
        pollInterval: Duration = .milliseconds(400)
    ) {
        self.pasteboard = pasteboard
        self.uploader = uploader
        self.deviceID = deviceID
        self.pollInterval = pollInterval
        self.lastChangeCount = pasteboard.changeCount
    }

    // MARK: - Lifecycle

    public var isRunning: Bool { pollTask != nil }

    public var isPaused: Bool { paused }

    /// Starts the polling loop. Safe to call repeatedly.
    public func start() {
        guard pollTask == nil else { return }
        // Re-baseline on start so content copied before launch is not
        // uploaded as a "new" event.
        lastChangeCount = pasteboard.changeCount
        pollTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await self.tick()
                try? await Task.sleep(for: self.pollInterval)
            }
        }
    }

    /// Stops the polling loop. Safe to call repeatedly.
    public func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Pauses automatic uploads. Copies made while paused are not
    /// uploaded, now or on resume.
    public func pause() { paused = true }

    /// Resumes automatic uploads. The baseline is already current, so
    /// nothing copied while paused is uploaded retroactively.
    public func resume() { paused = false }

    // MARK: - One poll step (also what the loop calls)

    /// Performs a single poll step. Public so tests can drive the
    /// monitor deterministically without waiting on the timer.
    public func tick() async {
        let currentCount = pasteboard.changeCount
        if paused {
            // Keep the baseline current while paused.
            lastChangeCount = currentCount
            return
        }

        // Retry a pending upload first, with the same event id.
        if let pending = pendingUpload {
            do {
                _ = try await uploader.upload(pending)
                pendingUpload = nil
                lastUploadedText = pending.content
                lastUploadAt = Date()
                lastError = nil
                lastErrorMessage = nil
            } catch let error as APIError {
                record(error)
                if !error.isRetryable {
                    pendingUpload = nil
                }
            } catch {
                record(.transport(error.localizedDescription))
            }
            // If the pasteboard has not moved on, there is nothing new
            // to do; the (possibly still pending) event is retried on
            // the next tick.
            if currentCount == lastChangeCount { return }
            // The pasteboard moved on: the newer copy supersedes the
            // pending event (no offline queue in M2).
            pendingUpload = nil
        }

        guard currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount

        // Never auto-upload concealed/transient/auto-generated content
        // (e.g. a password copied from a password manager). Checked
        // before reading the text; baseline is already current, so it
        // is not picked up later either. Manual push remains explicit.
        guard !pasteboard.isSensitiveOrTransient else { return }

        guard let text = pasteboard.plainText(), !text.isEmpty else { return }
        // Same text as the last successful upload is not a new event.
        guard text != lastUploadedText else { return }

        let event = EntryUpload(
            id: UUID(), deviceId: deviceID, content: text, clientCreatedAt: Date()
        )
        do {
            _ = try await uploader.upload(event)
            lastUploadedText = text
            lastUploadAt = Date()
            lastError = nil
            lastErrorMessage = nil
        } catch let error as APIError {
            record(error)
            // Keep retryable failures as the pending event (same id is
            // reused on the next tick). Non-retryable failures are
            // dropped — retrying them would fail the same way.
            pendingUpload = error.isRetryable ? event : nil
        } catch {
            record(.transport(error.localizedDescription))
            pendingUpload = event
        }
    }

    // MARK: - Explicit user actions

    /// Manual "Push Current Clipboard": uploads the current text now,
    /// even if it equals the last uploaded text, and even while paused.
    /// Throws when the clipboard has no plain text or the upload fails;
    /// a retryable failure is kept as the pending event (same id).
    public func pushCurrentClipboard() async throws {
        guard let text = pasteboard.plainText(), !text.isEmpty else {
            throw MonitorError.emptyClipboard
        }
        let event = EntryUpload(
            id: UUID(), deviceId: deviceID, content: text, clientCreatedAt: Date()
        )
        do {
            _ = try await uploader.upload(event)
            lastUploadedText = text
            lastUploadAt = Date()
            lastChangeCount = pasteboard.changeCount
            // The current text is now uploaded; any older pending event
            // is superseded.
            pendingUpload = nil
            lastError = nil
            lastErrorMessage = nil
        } catch let error as APIError {
            record(error)
            pendingUpload = error.isRetryable ? event : nil
            throw error
        } catch {
            record(.transport(error.localizedDescription))
            pendingUpload = event
            throw error
        }
    }

    /// Explicit "Copy" of a remote entry: one normal pasteboard write,
    /// then the baseline is moved past it so the monitor does not
    /// re-upload its own write. This is the ONLY place remote content
    /// is written to the local pasteboard.
    public func copyRemoteEntry(_ entry: Entry) {
        guard pasteboard.writePlainText(entry.content) else {
            lastErrorMessage = "Could not write to the clipboard."
            return
        }
        lastChangeCount = pasteboard.changeCount
        lastUploadedText = entry.content
        lastErrorMessage = nil
    }

    // MARK: - Status

    public var status: MonitorStatus {
        MonitorStatus(
            isRunning: pollTask != nil,
            isPaused: paused,
            lastUploadAt: lastUploadAt,
            hasPendingUpload: pendingUpload != nil,
            lastErrorMessage: lastErrorMessage
        )
    }

    private func record(_ error: APIError) {
        lastError = error
        lastErrorMessage = error.userMessage
    }
}
