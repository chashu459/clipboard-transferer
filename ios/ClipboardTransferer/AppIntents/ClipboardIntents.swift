import AppIntents
import Foundation
import ClipboardCore

/// App Shortcuts: Push Text and Latest Clip, usable from Shortcuts,
/// Siri, Spotlight, and the Action button without opening the app.
///
/// Both run against the shared configuration (App Group settings +
/// Keychain token) through `SharedClient`, as this same iPhone.
/// Asymmetric sync holds: Push uploads only the text handed to the
/// intent by the user/shortcut; Latest Clip returns the newest entry
/// as a value and never writes the local clipboard.

/// Pushes text handed to the intent into shared history. Deliberately
/// takes the text as a parameter rather than reading the clipboard:
/// reading `UIPasteboard` from an intent can hit the iOS
/// paste-permission prompt, while a Shortcuts workflow can pass
/// clipboard contents in explicitly if that's what the user wants.
struct PushTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Push Text"
    static let description = IntentDescription(
        "Push text to shared clipboard history as this iPhone."
    )
    static let openAppWhenRun = false

    @Parameter(title: "Text")
    var text: String

    static var parameterSummary: some ParameterSummary {
        Summary("Push \(\.$text) to shared history")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let result: PushResult
        do {
            result = try await SharedClient.push(text: text)
        } catch {
            throw ClipboardIntentError(message: Self.message(for: error))
        }
        return .result(
            dialog: result.isDuplicate
                ? "Already the newest entry in shared history."
                : "Pushed to shared history."
        )
    }

    private static func message(for error: Error) -> String {
        if let sharedError = error as? SharedClientError {
            return sharedError.errorDescription ?? "Not configured."
        }
        if let apiError = error as? APIError {
            return apiError.userMessage
        }
        if case ManualClipboardError.emptyClipboard = error {
            return "There was no text to push."
        }
        return "Push failed. Check that Tailscale is connected, then try again."
    }
}

/// Returns the newest shared entry's text as the intent result (for
/// use in Shortcuts workflows) and shows it in the dialog. Read-only:
/// the local clipboard is never written.
struct LatestClipIntent: AppIntent {
    static let title: LocalizedStringResource = "Latest Clip"
    static let description = IntentDescription(
        "Get the newest clip from shared clipboard history."
    )
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let entry: Entry?
        do {
            entry = try await SharedClient.latestEntry()
        } catch {
            throw ClipboardIntentError(message: Self.message(for: error))
        }
        guard let entry else {
            throw ClipboardIntentError(
                message: "Shared history is empty — nothing has been pushed yet."
            )
        }
        return .result(
            value: entry.content,
            dialog: IntentDialog(stringLiteral: entry.content)
        )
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
/// token; clip content appears only as the Latest Clip result/dialog
/// the user explicitly asked for.
struct ClipboardIntentError: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// Registers both intents as App Shortcuts (Shortcuts app, Siri,
/// Spotlight, Action button) with spoken phrases.
struct ClipboardShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PushTextIntent(),
            phrases: [
                "Push text to \(.applicationName)",
                "Push to \(.applicationName)",
            ],
            shortTitle: "Push Text",
            systemImageName: "square.and.arrow.up"
        )
        AppShortcut(
            intent: LatestClipIntent(),
            phrases: [
                "Latest clip from \(.applicationName)",
                "Get latest clip from \(.applicationName)",
            ],
            shortTitle: "Latest Clip",
            systemImageName: "doc.on.clipboard"
        )
    }
}
