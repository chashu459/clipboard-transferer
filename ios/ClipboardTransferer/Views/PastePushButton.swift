import SwiftUI

/// The prominent Push Clipboard affordance: SwiftUI's system
/// `PasteButton` (the SwiftUI face of `UIPasteControl`).
///
/// Why a paste button instead of a plain button reading
/// `UIPasteboard`: since iOS 16, an app reading pasteboard content
/// copied in another app can trigger the system "Allow Paste"
/// permission prompt. The paste button is Apple's answer — the tap
/// itself is the user's explicit consent, the system hands over the
/// content, and no prompt appears. That matches this app's rule that
/// the clipboard is read only from an explicit user action.
///
/// (A hand-rolled `UIPasteControl` in a `UIViewRepresentable` with a
/// coordinator target never enabled on device; the native SwiftUI
/// control handles enablement itself.)
///
/// The button's own label is the system "Paste" wording. Tapping it
/// hands the clipboard text to the caller, which pushes it to shared
/// history in the same gesture. Only plain text is accepted;
/// anything else (empty clipboard, image, files) reports through
/// `onNoText` and uploads nothing.
struct PastePushButton: View {
    /// Icon-only rendering for toolbar placement.
    var iconOnly = false
    /// Called with the clipboard's plain text.
    var onText: (String) -> Void
    /// Called when no plain text was delivered.
    var onNoText: () -> Void

    var body: some View {
        Group {
            if iconOnly {
                pasteButton.labelStyle(.iconOnly)
            } else {
                pasteButton
            }
        }
        .accessibilityLabel("Push clipboard")
        .accessibilityHint("Uploads the current clipboard text to shared history")
    }

    private var pasteButton: some View {
        PasteButton(payloadType: String.self) { strings in
            if let text = strings.first, !text.isEmpty {
                onText(text)
            } else {
                onNoText()
            }
        }
        .buttonBorderShape(.capsule)
    }
}
