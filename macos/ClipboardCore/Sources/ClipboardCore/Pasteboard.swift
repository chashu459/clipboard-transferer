import Foundation

/// The minimal pasteboard surface the monitor needs.
///
/// macOS has no general clipboard-change notification, so the monitor
/// polls `changeCount` and only reads content when it changes. The app
/// target implements this with `NSPasteboard.general`; tests use a fake.
///
/// Only plain text is supported in M2. The monitor never clears the
/// pasteboard and never writes to it except for one explicit user
/// action: copying a selected remote entry.
public protocol Pasteboard: Sendable {
    /// Monotonic counter that increments on every pasteboard write.
    var changeCount: Int { get }

    /// The current plain-text content, or nil when the pasteboard holds
    /// no plain text (images, files, empty, …).
    func plainText() -> String?

    /// Writes plain text to the pasteboard (a single normal write).
    /// Returns false when the write failed. Used only for the explicit
    /// "Copy" action on a remote entry.
    @discardableResult
    func writePlainText(_ text: String) -> Bool
}
