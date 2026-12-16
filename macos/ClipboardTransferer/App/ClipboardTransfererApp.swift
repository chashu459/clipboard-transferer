import SwiftUI

/// Menu-bar-only app: no Dock icon (LSUIElement in Info.plist), no
/// windows, no custom image assets — the menu-bar icon is the SF Symbol
/// "doc.on.clipboard".
///
/// Monitoring starts when the popover first opens (see ContentView's
/// `.task`, which calls `AppState.startup()`); quitting via the popover
/// stops the monitor first.
@main
struct ClipboardTransfererApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        MenuBarExtra("Clipboard Transferer", systemImage: "doc.on.clipboard") {
            ContentView()
                .environmentObject(appState)
        }
        .menuBarExtraStyle(.window)
    }
}
