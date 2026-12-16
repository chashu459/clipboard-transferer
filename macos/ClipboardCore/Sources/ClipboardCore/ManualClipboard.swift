import Foundation

/// Failures of an explicit manual clipboard action.
public enum ManualClipboardError: Error, Sendable, Equatable {
    /// The clipboard holds no plain text (empty, image, files, …),
    /// so there is nothing to push.
    case emptyClipboard
    /// Writing a remote entry to the local pasteboard failed.
    case pasteboardWriteFailed
}

/// Explicit, user-initiated clipboard transfer — the iOS client's only
/// way to move clipboard content in either direction (M4).
///
/// The asymmetric-sync invariant holds by construction:
/// - Upload happens only when `push` / `pushCurrentClipboard` is called
///   from an explicit user action. There is no monitoring, no polling,
///   and no automatic upload.
/// - The local pasteboard is written only by `copyRemoteEntry`, called
///   from an explicit Copy action. Fetching history never touches the
///   pasteboard (see `HistoryService`).
///
/// Each push is a distinct event with a fresh UUID. The backend
/// deduplicates a push whose content exactly matches the newest
/// entry, returning that entry instead of inserting a copy; the
/// result flags that case. There is no persistent retry
/// queue (deferred to M3): if an upload fails, the error is thrown to
/// the caller and the user can push again, which creates a new event.
///
/// Nothing here logs clipboard content.
/// Outcome of a push: the stored entry, and whether the backend
/// recognised it as a duplicate of the newest entry (nothing new
/// was inserted).
public struct PushResult: Sendable, Equatable {
    public let entry: Entry
    public let isDuplicate: Bool

    public init(entry: Entry, isDuplicate: Bool) {
        self.entry = entry
        self.isDuplicate = isDuplicate
    }
}

public final class ManualClipboardService: Sendable {
    private let pasteboard: any Pasteboard
    private let uploader: any EntryUploader
    private let deviceID: UUID

    public init(
        pasteboard: any Pasteboard,
        uploader: any EntryUploader,
        deviceID: UUID
    ) {
        self.pasteboard = pasteboard
        self.uploader = uploader
        self.deviceID = deviceID
    }

    /// Pushes text the user explicitly handed over — on iOS, the text
    /// delivered by a `UIPasteControl` tap, which is the system
    /// affordance for prompt-free, user-initiated paste access. The
    /// pasteboard itself is not read here.
    ///
    /// Throws `ManualClipboardError.emptyClipboard` for empty text;
    /// oversize content is rejected by the server (413, surfaced as
    /// `APIError.tooLarge`). Returns the stored entry.
    @discardableResult
    public func push(text: String) async throws -> PushResult {
        guard !text.isEmpty else {
            throw ManualClipboardError.emptyClipboard
        }
        // Event id and payload travel together in EntryUpload, so a
        // future retry queue (M3) can persist and replay this exact
        // event without UI changes.
        let event = EntryUpload(
            id: UUID(), deviceId: deviceID, content: text, clientCreatedAt: Date()
        )
        let stored = try await uploader.upload(event)
        return PushResult(entry: stored, isDuplicate: stored.id != event.id)
    }

    /// Pushes the current pasteboard text, reading the pasteboard now.
    /// Only call this from an explicit user action: on iOS a direct
    /// pasteboard read can trigger the system paste-permission prompt,
    /// which is why the iOS app prefers `push(text:)` fed by
    /// `UIPasteControl`. Throws `ManualClipboardError.emptyClipboard`
    /// when the pasteboard holds no plain text.
    @discardableResult
    public func pushCurrentClipboard() async throws -> PushResult {
        guard let text = pasteboard.plainText(), !text.isEmpty else {
            throw ManualClipboardError.emptyClipboard
        }
        return try await push(text: text)
    }

    /// Explicit Copy of a remote entry: one normal pasteboard write.
    /// This is the ONLY place remote content is written to the local
    /// pasteboard. Throws `ManualClipboardError.pasteboardWriteFailed`
    /// when the write fails. The copied content is not uploaded again —
    /// this client has no monitoring to re-upload it.
    public func copyRemoteEntry(_ entry: Entry) throws {
        guard pasteboard.writePlainText(entry.content) else {
            throw ManualClipboardError.pasteboardWriteFailed
        }
    }
}
