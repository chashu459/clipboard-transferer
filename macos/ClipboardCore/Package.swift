// swift-tools-version: 6.0
// ClipboardCore — testable logic for the clipboard-transferer macOS client.
//
// Foundation only: no AppKit, SwiftUI, or Security here, so this package
// builds and tests on Linux as well as macOS. All Apple-only behaviour
// (NSPasteboard, Keychain, UserDefaults) lives behind the protocols in
// this package and is implemented by adapters in the Xcode app target.
//
// No third-party dependencies.
import PackageDescription

let package = Package(
    name: "ClipboardCore",
    // Duration / Task.sleep(for:) require macOS 13+; the app targets 14.
    // (Ignored on Linux, where this package is also tested.)
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ClipboardCore", targets: ["ClipboardCore"]),
    ],
    targets: [
        .target(name: "ClipboardCore", path: "Sources/ClipboardCore"),
        .testTarget(name: "ClipboardCoreTests", dependencies: ["ClipboardCore"], path: "Tests/ClipboardCoreTests"),
    ]
)
