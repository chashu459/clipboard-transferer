import SwiftUI

/// The share sheet UI: preview of what will be pushed, an explicit
/// Push button, progress, and plain-words success/error states.
/// Nothing uploads until Push is tapped.
struct ShareView: View {
    @ObservedObject var model: ShareModel

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                content
                Spacer()
            }
            .padding()
            .navigationTitle("Push to Shared History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancel() }
                        .disabled(isPushing)
                }
            }
        }
    }

    private var isPushing: Bool {
        if case .pushing = model.phase { return true }
        return false
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            HStack(spacing: 8) {
                ProgressView()
                Text("Reading shared item…")
                    .foregroundStyle(.secondary)
            }

        case .ready(let text):
            preview(text)
            pushButton(title: "Push")

        case .pushing(let text):
            preview(text)
            HStack(spacing: 8) {
                ProgressView()
                Text("Pushing…")
                    .foregroundStyle(.secondary)
            }

        case .pushed:
            Label("Pushed to shared history.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.headline)

        case .alreadyInHistory:
            Label("Already the newest entry.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.headline)

        case .failed(let message, let text):
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
            preview(text)
            pushButton(title: "Try Again")

        case .unavailable(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
        }
    }

    private func preview(_ text: String) -> some View {
        ScrollView {
            Text(text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .frame(maxHeight: 220)
        .padding(12)
        .background(Color.secondary.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityLabel("Text to push: \(text)")
    }

    private func pushButton(title: String) -> some View {
        Button {
            model.push()
        } label: {
            Text(title)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }
}
