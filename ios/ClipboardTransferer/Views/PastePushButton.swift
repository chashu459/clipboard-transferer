import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The prominent Push Clipboard affordance: a system `UIPasteControl`.
///
/// Why a paste control instead of a plain button reading
/// `UIPasteboard`: since iOS 16, an app reading pasteboard content
/// copied in another app can trigger the system "Allow Paste"
/// permission prompt. `UIPasteControl` is Apple's answer — the tap
/// itself is the user's explicit consent, the system hands over the
/// item providers, and no prompt appears. That matches this app's
/// rule that the clipboard is read only from an explicit user action.
///
/// The control's own label is the system "Paste" wording; the
/// surrounding UI explains that tapping it pushes the current
/// clipboard to shared history. Only plain text is accepted; anything
/// else (empty clipboard, image, files) reports through `onNoText`
/// and uploads nothing.
struct PastePushButton: UIViewRepresentable {
    /// Called on the main queue with the clipboard's plain text.
    var onText: (String) -> Void
    /// Called on the main queue when no plain text was delivered.
    var onNoText: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onText: onText, onNoText: onNoText)
    }

    func makeUIView(context: Context) -> UIPasteControl {
        let configuration = UIPasteControl.Configuration()
        configuration.displayMode = .iconAndLabel
        configuration.cornerStyle = .capsule
        let control = UIPasteControl(configuration: configuration)
        control.target = context.coordinator
        control.accessibilityLabel = "Push clipboard"
        control.accessibilityHint = "Uploads the current clipboard text to shared history"
        return control
    }

    func updateUIView(_ uiView: UIPasteControl, context: Context) {
        context.coordinator.onText = onText
        context.coordinator.onNoText = onNoText
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: UIPasteControl,
        context: Context
    ) -> CGSize? {
        uiView.intrinsicContentSize
    }

    /// Receives the paste from the control. The system calls
    /// `paste(itemProviders:)` only in response to the user's tap.
    final class Coordinator: NSObject, UIPasteConfigurationSupporting {
        var onText: (String) -> Void
        var onNoText: () -> Void

        // The paste control reads accepted types from its target's
        // paste configuration and stays disabled when the pasteboard
        // holds none of them. `public.plain-text` alone is too narrow
        // — apps typically write `public.utf8-plain-text` /
        // `public.text` — so accept the broader text family. The
        // content is still loaded as a plain string only.
        var pasteConfiguration: UIPasteConfiguration? = UIPasteConfiguration(
            acceptableTypeIdentifiers: [
                UTType.text.identifier,
                UTType.plainText.identifier,
                UTType.utf8PlainText.identifier,
            ]
        )

        init(onText: @escaping (String) -> Void, onNoText: @escaping () -> Void) {
            self.onText = onText
            self.onNoText = onNoText
        }

        func paste(itemProviders: [NSItemProvider]) {
            guard let provider = itemProviders.first(
                where: { $0.canLoadObject(ofClass: NSString.self) }
            ) else {
                DispatchQueue.main.async { [onNoText] in onNoText() }
                return
            }
            provider.loadObject(ofClass: NSString.self) { [onText, onNoText] object, _ in
                // Completion runs on an arbitrary queue; hop to main
                // before touching UI state. The text is passed through
                // only — never logged.
                DispatchQueue.main.async {
                    if let text = object as? String, !text.isEmpty {
                        onText(text)
                    } else {
                        onNoText()
                    }
                }
            }
        }
    }
}
