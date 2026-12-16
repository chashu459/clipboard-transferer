import AppIntents
import Foundation
import UIKit
import ClipboardCore

// Member of BOTH the app target and the ClipboardControls widget
// extension target (see ios/README.md, "Add the Controls target").
// The intents behind the two Control Center controls. Both are
// explicit taps, so asymmetric sync holds: Push uploads the phone
// clipboard only when tapped; Copy Latest writes the phone
// clipboard only when tapped. Nothing runs on its own.

/// Pushes this iPhone's current clipboard text to shared history.
/// Reading the pasteboard from an intent may trigger the iOS
/// paste-permission prompt; if the read comes back empty (denied
/// or no text), the intent fails with a plain-words message and
/// uploads nothing.
struct PushClipboardIntent: AppIntent {
    static let title: LocalizedStringResource = "Push Clipboard"
    static let description = IntentDescription(
        "Push this iPhone's clipboard text to shared history."
    )
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = await MainActor.run { UIPasteboard.general.string }
        guard let text, !text.isEmpty else {
            throw ControlIntentError(
                message: "No clipboard text to push (or paste access was denied)."
            )
        }
        do {
            try await SharedClient.push(text: text)
        } catch {
            throw ControlIntentError(message: Self.message(for: error))
        }
        return .result(dialog: "Pushed to shared history.")
    }

    private static func message(for error: Error) -> String {
        if let sharedError = error as? SharedClientError {
            return sharedError.errorDescription ?? "Not configured."
        }
        if let apiError = error as? APIError {
            return apiError.userMessage
        }
        return "Push failed. Check that Tailscale is connected, then try again."
    }
}

/// Copies the newest shared entry onto this iPhone's clipboard.
struct CopyLatestClipIntent: AppIntent {
    static let title: LocalizedStringResource = "Copy Latest Clip"
    static let description = IntentDescription(
        "Copy the newest clip from shared history to this iPhone's clipboard."
    )
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let entry: Entry?
        do {
            entry = try await SharedClient.latestEntry()
        } catch {
            throw ControlIntentError(message: Self.message(for: error))
        }
        guard let entry else {
            throw ControlIntentError(
                message: "Shared history is empty — nothing has been pushed yet."
            )
        }
        await MainActor.run { UIPasteboard.general.string = entry.content }
        return .result(dialog: "Latest clip copied.")
    }

    private static func message(for error: Error) -> String {
        if let sharedError = error as? SharedClientError {
            return sharedError.errorDescription ?? "Not configured."
        }
        if let apiError = error as? APIError {
            return apiError.userMessage
        }
        return "Could not reach the server. Check that Tailscale is connected, then try again."
    }
}

/// Intent failure with a plain-words message. Never contains the
/// token or clip content.
struct ControlIntentError: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}
