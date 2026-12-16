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

    /// True when the current pasteboard content is marked concealed,
    /// transient, or auto-generated (the org.nspasteboard.* marker
    /// convention password managers use). Automatic upload must skip
    /// such content without reading it; an explicit manual push is
    /// still the user's call.
    var isSensitiveOrTransient: Bool { get }

    /// Writes plain text to the pasteboard (a single normal write).
    /// Returns false when the write failed. Used only for the explicit
    /// "Copy" action on a remote entry.
    @discardableResult
    func writePlainText(_ text: String) -> Bool

    /// Empties the pasteboard. Explicit user action only.
    @discardableResult
    func clear() -> Bool
}

public extension Pasteboard {
    /// Fakes and other minimal conformers have no marker types.
    var isSensitiveOrTransient: Bool { false }

    /// Minimal conformers cannot clear.
    func clear() -> Bool { false }
}
