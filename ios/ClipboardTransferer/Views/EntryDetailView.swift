import SwiftUI
import ClipboardCore

/// Full contents and metadata for one history entry.
///
/// Opening this view never touches the clipboard. The explicit Copy
/// button is the only way the entry reaches this iPhone's clipboard,
/// and copying does not upload anything.
struct EntryDetailView: View {
    @EnvironmentObject private var appState: AppState
    let item: HistoryEntry
    @State private var justCopied = false

    var body: some View {
        List {
            Section {
                Text(item.entry.content)
                    .textSelection(.enabled)
                    .padding(.vertical, 4)
            }
            Section {
                Button {
                    if appState.copyRemoteEntry(item.entry) {
                        justCopied = true
                    }
                } label: {
                    Label(
                        justCopied ? "Copied" : "Copy to Clipboard",
                        systemImage: justCopied ? "checkmark.circle.fill" : "doc.on.doc"
                    )
                    .font(.headline)
                }
                .disabled(!appState.isRegistered)
                .accessibilityLabel("Copy this entry to the clipboard")
                .accessibilityHint("Writes this text to this iPhone's clipboard. Nothing is uploaded.")
            }
            Section("Details") {
                LabeledContent("From", value: item.deviceName ?? "Unknown device")
                if item.entry.deviceId == appState.deviceID {
                    LabeledContent("Origin", value: "This iPhone")
                }
                LabeledContent(
                    "Copied",
                    value: item.entry.clientCreatedAt.formatted(date: .abbreviated, time: .standard)
                )
                LabeledContent(
                    "Received by server",
                    value: item.entry.serverReceivedAt.formatted(date: .abbreviated, time: .standard)
                )
            }
        }
        .navigationTitle("Entry")
        .navigationBarTitleDisplayMode(.inline)
    }
}
