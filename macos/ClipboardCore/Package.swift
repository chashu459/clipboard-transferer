// swift-tools-version: 6.0
// ClipboardCore — testable logic for the clipboard-transferer clients
// (macOS M2, iOS M4).
//
// Foundation only: no AppKit, UIKit, SwiftUI, or Security here, so this
// package builds and tests on Linux as well as macOS/iOS. All
// Apple-only behaviour (NSPasteboard/UIPasteboard, Keychain,
// UserDefaults) lives behind the protocols in this package and is
// implemented by adapters in each Xcode app target.
//
// No third-party dependencies.
import PackageDescription

let package = Package(
    name: "ClipboardCore",
    // Duration / Task.sleep(for:) require macOS 13+ / iOS 16+; the apps
    // target macOS 14 and iOS 18. (Ignored on Linux, where this package
    // is also tested.)
    platforms: [.macOS(.v14), .iOS(.v18)],
    products: [
        .library(name: "ClipboardCore", targets: ["ClipboardCore"]),
    ],
    targets: [
        .target(name: "ClipboardCore", path: "Sources/ClipboardCore"),
        .testTarget(name: "ClipboardCoreTests", dependencies: ["ClipboardCore"], path: "Tests/ClipboardCoreTests"),
    ]
)
