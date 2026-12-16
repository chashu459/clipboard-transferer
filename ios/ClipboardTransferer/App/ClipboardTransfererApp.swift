import SwiftUI
import UIKit

/// Native iOS client (M4): browse shared clipboard history, push the
/// current clipboard explicitly, and copy remote entries explicitly.
///
/// No clipboard monitoring, no background polling, no automatic upload
/// or download — see `AppState` for the invariant. Registration and
/// the first history fetch happen when the history screen appears;
/// nothing reads the clipboard at launch.
@main
struct ClipboardTransfererApp: App {
    @StateObject private var appState: AppState

    init() {
        // Default registration name: the iPhone's local device name.
        // On current iOS this is the generic model name ("iPhone")
        // unless the app holds the user-assigned-device-name
        // entitlement; the user can rename it in Settings either way.
        _appState = StateObject(
            wrappedValue: AppState(defaultDeviceName: UIDevice.current.name)
        )
    }

    var body: some Scene {
        WindowGroup {
            HistoryView()
                .environmentObject(appState)
        }
    }
}
