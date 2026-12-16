import AppIntents
import SwiftUI
import WidgetKit

// Control Center controls (iOS 18+). This file is the widget
// extension target's only source of its own; the intents it runs
// live in ios/Shared/ControlIntents.swift, shared with the app.
// See ios/README.md, "Add the Controls target", for the one-time
// Xcode setup. The extension's deployment target is iOS 18.0.

/// Tap: push this iPhone's clipboard text to shared history.
struct PushClipboardControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.jiashuwangpersonalteam.ClipboardTransferer.PushClipboard") {
            ControlWidgetButton(action: PushClipboardIntent()) {
                Label("Push Clipboard", systemImage: "square.and.arrow.up.on.clipboard")
            }
        }
        .displayName("Push Clipboard")
        .description("Push this iPhone's clipboard to shared history.")
    }
}

/// Tap: copy the newest shared clip onto this iPhone's clipboard.
struct CopyLatestClipControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.jiashuwangpersonalteam.ClipboardTransferer.CopyLatestClip") {
            ControlWidgetButton(action: CopyLatestClipIntent()) {
                Label("Copy Latest Clip", systemImage: "doc.on.clipboard")
            }
        }
        .displayName("Copy Latest Clip")
        .description("Copy the newest shared clip to this iPhone's clipboard.")
    }
}

@main
struct ClipboardControlsBundle: WidgetBundle {
    var body: some Widget {
        PushClipboardControl()
        CopyLatestClipControl()
    }
}
