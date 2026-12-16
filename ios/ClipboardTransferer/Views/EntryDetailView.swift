import SwiftUI
import ClipboardCore

/// Full contents and metadata for one history entry.
///
/// Opening this view never touches the clipboard. The explicit Copy
/// button is the only way the entry reaches this iPhone's clipboard,
/// and copying does not upload anything.
struct EntryDetailView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let item: HistoryEntry
    @State private var justCopied = false
    @State private var confirmingDelete = false

    /// The live row from history, so pin state stays current after
    /// toggling here; falls back to the snapshot we were opened with.
    private var current: HistoryEntry {
        appState.history.first(where: { $0.id == item.id }) ?? item
    }

    var body: some View {
        List {
            Section {
                Text(current.entry.content)
                    .textSelection(.enabled)
                    .padding(.vertical, 4)
            }
            Section {
                Button {
                    if appState.copyRemoteEntry(current.entry) {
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
                Button {
                    Task { await appState.togglePinned(current) }
                } label: {
                    Label(
                        current.entry.pinned ? "Unpin" : "Pin",
                        systemImage: current.entry.pinned ? "pin.slash" : "pin"
                    )
                }
                .accessibilityHint("Pinned entries stay on top and are never pruned.")
                Button(role: .destructive) {
                    confirmingDelete = true
                } label: {
                    Label("Delete from Shared History", systemImage: "trash")
                }
            }
            Section("Details") {
                LabeledContent("From", value: current.deviceName ?? "Unknown device")
                if current.entry.deviceId == appState.deviceID {
                    LabeledContent("Origin", value: "This iPhone")
                }
                LabeledContent(
                    "Copied",
                    value: current.entry.clientCreatedAt.formatted(date: .abbreviated, time: .standard)
                )
                LabeledContent("Pinned", value: current.entry.pinned ? "Yes" : "No")
                LabeledContent(
                    "Received by server",
                    value: current.entry.serverReceivedAt.formatted(date: .abbreviated, time: .standard)
                )
            }
        }
        .navigationTitle("Entry")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .confirmationDialog(
            "Delete this entry from shared history?",
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                Task {
                    await appState.deleteEntry(current)
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}
