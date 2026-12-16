import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import ClipboardCore

/// Share Extension entry point: share plain text or a web URL from
/// any app straight into shared clipboard history.
///
/// The upload is an explicit user action (the Push button in
/// `ShareView`) — opening the share sheet uploads nothing, and the
/// local clipboard is never read or written here. Configuration
/// (server URL, token, device identity) comes from the App Group
/// shared with the app; if the app hasn't been configured yet, the
/// sheet says so and uploads nothing.
///
/// Xcode template note: the generated `ShareViewController` and
/// `MainInterface.storyboard` are replaced by this file — set the
/// extension's `NSExtensionPrincipalClass` to
/// `$(PRODUCT_MODULE_NAME).ShareViewController` and delete the
/// storyboard reference (exact steps in ios/README.md).
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        model.onFinish = { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        model.onCancel = { [weak self] in
            self?.extensionContext?.cancelRequest(
                withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
            )
        }

        let hosting = UIHostingController(rootView: ShareView(model: model))
        addChild(hosting)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        hosting.didMove(toParent: self)

        Task { await model.load(from: extensionContext) }
    }
}

/// State + actions for the share sheet. Main-actor isolated; the
/// network upload runs in a Task and never blocks the sheet.
@MainActor
final class ShareModel: ObservableObject {
    enum Phase: Equatable {
        /// Reading the shared item's attachments.
        case loading
        /// Ready to push; `text` is what will be uploaded.
        case ready(text: String)
        /// Nothing shareable (no plain text / URL), or not configured.
        case unavailable(message: String)
        case pushing(text: String)
        case pushed
        case alreadyInHistory
        case failed(message: String, text: String)
    }

    @Published private(set) var phase: Phase = .loading

    var onFinish: (() -> Void)?
    var onCancel: (() -> Void)?

    /// Extracts plain text (preferred) or a web URL from the shared
    /// item. Selected-text shares arrive as text; page shares from
    /// Safari arrive as a URL, uploaded as its absolute string.
    func load(from context: NSExtensionContext?) async {
        guard SharedClient.isConfigured else {
            phase = .unavailable(
                message: SharedClientError.notConfigured.errorDescription
                    ?? "Open Clipboard Transferer and configure Settings first."
            )
            return
        }
        let providers = (context?.inputItems as? [NSExtensionItem])?
            .flatMap { $0.attachments ?? [] } ?? []

        if let text = await firstString(from: providers, type: .plainText),
           !text.isEmpty {
            phase = .ready(text: text)
            return
        }
        if let url = await firstURL(from: providers) {
            phase = .ready(text: url.absoluteString)
            return
        }
        phase = .unavailable(
            message: "Nothing to push — this share has no plain text or web URL."
        )
    }

    func push() {
        let text: String
        switch phase {
        case .ready(let readyText), .failed(_, let readyText):
            text = readyText
        default:
            return
        }
        phase = .pushing(text: text)
        Task {
            do {
                let result = try await SharedClient.push(text: text)
                phase = result.isDuplicate ? .alreadyInHistory : .pushed
                // Brief confirmation, then dismiss the sheet.
                try? await Task.sleep(for: .milliseconds(700))
                onFinish?()
            } catch {
                phase = .failed(message: Self.message(for: error), text: text)
            }
        }
    }

    func cancel() {
        onCancel?()
    }

    // MARK: - Attachment loading

    private func firstString(from providers: [NSItemProvider], type: UTType) async -> String? {
        for provider in providers where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            if let item = try? await provider.loadItem(forTypeIdentifier: type.identifier),
               let text = item as? String {
                return text
            }
        }
        return nil
    }

    private func firstURL(from providers: [NSItemProvider]) async -> URL? {
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let item = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier),
               let url = item as? URL {
                return url
            }
        }
        return nil
    }

    /// Plain-words error, never containing the token or shared text.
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
