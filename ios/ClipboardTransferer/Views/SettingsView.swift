import SwiftUI
import ClipboardCore

/// Server, token, and device-name configuration.
///
/// The token field is secure-entry and is cleared after saving; the
/// stored token is never shown again. It lives only in the Keychain
/// (see `KeychainTokenStore`). There is no monitoring option — iOS
/// never monitors the clipboard in this app.
struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var serverURLText = ""
    @State private var tokenText = ""
    @State private var deviceNameText = ""
    @State private var testResult: String?
    @State private var isTesting = false

    var body: some View {
        NavigationStack {
            Form {
                // Feedback for the save actions lives at the top, where
                // it is visible without scrolling past the keyboard.
                if appState.statusMessage != nil || appState.lastError != nil {
                    Section {
                        if let statusMessage = appState.statusMessage {
                            Label(statusMessage, systemImage: "checkmark.circle")
                                .font(.callout)
                                .foregroundStyle(.green)
                        }
                        if let lastError = appState.lastError {
                            Label(lastError, systemImage: "exclamationmark.triangle")
                                .font(.callout)
                                .foregroundStyle(.red)
                        }
                    }
                }

                Section {
                    TextField("https://nas.<tailnet>.ts.net", text: $serverURLText)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityLabel("Server URL")
                    Button("Save URL") {
                        Task { await appState.saveServerURL(serverURLText) }
                    }
                } header: {
                    Text("Server")
                } footer: {
                    Text("The Tailscale Serve HTTPS endpoint. Plain http is rejected — the token and clips must never travel unencrypted. Tailscale must be connected on this iPhone.")
                }

                Section {
                    SecureField(
                        appState.hasToken ? "Token saved — paste to replace" : "API token",
                        text: $tokenText
                    )
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityLabel("API token")
                    Button("Save Token") {
                        let token = tokenText
                        tokenText = ""
                        Task { await appState.saveToken(token) }
                    }
                    .disabled(tokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("API token")
                } footer: {
                    Text("Stored only in this iPhone's Keychain — never in settings, files, or logs, and never shown again after saving.")
                }

                Section {
                    TextField("Device name", text: $deviceNameText)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Device name")
                    Button("Save Name") {
                        Task { await appState.renameDevice(to: deviceNameText) }
                    }
                    .disabled(
                        deviceNameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                } header: {
                    Text("This iPhone")
                } footer: {
                    Text("Shown next to clips pushed from this phone. Renaming keeps the same device identity.")
                }

                Section {
                    Button {
                        isTesting = true
                        testResult = nil
                        Task {
                            testResult = await appState.runConnectionTest()
                            isTesting = false
                        }
                    } label: {
                        HStack {
                            Text("Test Connection")
                            Spacer()
                            if isTesting {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isTesting)
                    if let testResult {
                        Text(testResult)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Connection")
                } footer: {
                    Text(appState.connectionStatus)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .onAppear {
                serverURLText = appState.settings.serverBaseURL
                deviceNameText = appState.deviceDisplayName
                    ?? appState.settings.deviceName
                    ?? ""
            }
            .onChange(of: appState.deviceDisplayName) { _, newName in
                if let newName {
                    deviceNameText = newName
                }
            }
        }
    }
}
