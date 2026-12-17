# Clipboard Transferer — macOS menu-bar app (M2)

A menu-bar-only macOS app (SwiftUI) that shares plain-text clipboard
clips between Macs via the M1 FastAPI backend. It uses the testable
`ClipboardCore` SwiftPM package in `../shared/ClipboardCore` for all logic;
this target only adds the Apple-only adapters (NSPasteboard, Keychain,
UserDefaults) and the SwiftUI popover UI.

> **Note: this Xcode project was hand-written on a Linux VM, where it
> cannot be built or opened in Xcode.** Open it in Xcode on a Mac; if
> Xcode reports a project issue (missing scheme, package resolution,
> signing), fix it there — that is expected, not a bug in the app code.
> Nothing in this folder has been compiled or run yet.

## Requirements

- macOS 14.0+ (deployment target) on the Mac that runs it.
- Xcode 16+ (the project uses Swift 6 language mode,
  `SWIFT_VERSION = 6.0`).
- The M1 backend deployed and reachable, plus the API token from the
  NAS deploy (see `../DEPLOY.md` for where the token comes from).

## Layout

```
macos/
  ClipboardCore/                  SwiftPM package: all testable logic
                                  (API client, monitor, history, settings).
                                  Foundation-only; builds on Linux.
  ClipboardTransferer/            Xcode app target (this app)
    ClipboardTransfererApp.swift  @main App: MenuBarExtra, SF Symbol icon.
    AppState.swift                @MainActor ObservableObject: owns the
                                  API client, device registration, monitor,
                                  history. Rebuilds the client when the
                                  server URL or token changes.
    Adapters.swift                Apple-only adapters: NSPasteboard,
                                  Keychain token store, UserDefaults stores.
    ContentView.swift             The popover UI.
    Info.plist                    Bundle id com.clipboard-transferer.app,
                                  LSUIElement = true (menu-bar-only).
  ClipboardTransferer.xcodeproj/  Hand-written Xcode project (see note above).
```

No App Sandbox: there is no entitlements file on purpose, so Keychain
access and network work without sandbox entitlements. No third-party
dependencies — Foundation / SwiftUI / AppKit / Security only.

## Build

From `macos/` on the Mac:

```sh
# Build the app (Debug). -target is used because this hand-written
# project ships no .xcscheme; Xcode creates a scheme automatically on
# first open, after which -scheme ClipboardTransferer also works.
xcodebuild -project ClipboardTransferer.xcodeproj \
  -target ClipboardTransferer -configuration Debug build

# Run the ClipboardCore unit tests (these also build on Linux):
cd ../shared/ClipboardCore && swift test
```

Or open `ClipboardTransferer.xcodeproj` in Xcode, pick **My Mac** as
the run destination, and press Run (⌘R).

First open in Xcode:

1. If Xcode asks about schemes, let it create one automatically for
   the `ClipboardTransferer` target (or Product → Scheme → New Scheme).
2. **Signing:** the project uses Automatic signing with no team set.
   Select your Apple ID team in Signing & Capabilities — any free
   Apple ID works; no paid entitlements are needed. If the build
   complains about a missing development team, that is the fix.
3. If Xcode cannot resolve the local package, check that
   `ClipboardCore` sits next to the `.xcodeproj` (it does in this repo:
   `shared/ClipboardCore`) and re-resolve with File → Packages →
   Resolve Package Versions.

## Configure (first launch)

Click the clipboard icon in the menu bar to open the popover. On first
launch it shows **Not configured** and the Settings section is
expanded — nothing is monitored until both are set. Once configured,
Settings collapses behind its header button on each open; click the
header to expand it again. Clicking a history entry copies it to the
local clipboard (a "Copied" toast confirms).

1. **Server URL** — the backend base URL, e.g.
   `https://nas.<tailnet>.ts.net` (replace `<tailnet>` with the real
   Tailscale tailnet name; no real URL is stored anywhere in this
   repo). Paste it and press **Save URL**.
2. **API token** — paste the backend API token and press **Save Token**.
   The token is stored only in the macOS Keychain (service
   `com.clipboard-transferer.api-token`, account `api-token`); it is
   never written to UserDefaults, a file, or a log, and it is never
   shown again after saving.
3. Press **Test Connection** — it reports in plain words whether the
   server is reachable and the token is accepted.

Settings are stored in UserDefaults as one JSON blob
(`com.clipboard-transferer.settings`); the device UUID and display name
live under `com.clipboard-transferer.device-id` /
`com.clipboard-transferer.device-name`.

## First-launch registration

When the popover is first opened with a URL and token configured, the
app registers this Mac with the backend (`POST /v1/devices`): it
generates a UUID once, persists it, and reuses it on every later
launch, so the Mac keeps one device record and its history attribution
stays stable. The default display name is the Mac's local computer
name (`Host.current().localizedName`, falling back to `Mac`); rename it
from the Settings section — renaming keeps the same UUID.

## Monitoring behaviour

- **Auto-upload (local → server):** while monitoring is running, the
  app polls the general pasteboard about every 400 ms and uploads new
  plain-text copies (`POST /v1/entries`). Content copied before launch
  is not uploaded. Copies made while paused are never uploaded
  retroactively. A failed upload with a retryable error (network
  failure, server 503) is retried with the same event id; a newer copy
  supersedes a pending one.
- **Remote → local is never automatic.** History refresh never writes
  to the pasteboard. The only way remote content reaches the local
  clipboard is the per-entry **Copy** button, which writes once via the
  monitor so the monitor does not re-upload its own write.
- **Pause / Resume:** pauses automatic uploads only; Push and Copy
  still work while paused.
- **Push Clipboard:** uploads the current clipboard text now, even if
  it is identical to the last upload and even while paused.
- **Refresh History:** fetches the newest 50 entries (newest first)
  with the originating device's name and copy time. History also
  refreshes when the popover opens.
- **Status line:** shows Running / Paused / Off, the last upload time,
  and whether an upload is pending or errored. The monitor status is
  re-read once a second while it runs.
- **Quit:** the Quit button stops the monitor, then terminates the app.

Known M2 behaviour: monitoring starts when the popover is first
opened, not at login — if the popover is never opened, nothing is
registered or uploaded. (A launch-time start is an M3 consideration;
the popover-open trigger is the deliberate M2 behaviour.)

## macOS permission prompts

- **Pasteboard:** reading/writing the general pasteboard needs no
  special entitlement and shows no permission prompt for a foreground
  app.
- **Keychain:** macOS prompts the first time the app reads or writes
  the token ("ClipboardTransferer wants to use your confidential
  information stored in …"). Allow it (optionally "Always Allow") or
  the token cannot be saved/loaded.
- **Network:** the app makes plain HTTPS requests to the server URL
  (Tailscale tailnet); no local-network prompt is expected for an
  outbound HTTPS connection.

## Limitations (M2)

- Plain text only — images, files, and rich content are not shared.
- No offline cache and no retry queue: if a newer copy arrives while
  an upload is pending, the pending event is dropped (deferred to M3).
- No login-item / launch-at-login yet — the app only runs while open.
- Monitoring starts on first popover open (see above).
- No token rotation UI — paste a new token in Settings if the server
  token is rotated.

## Troubleshooting

| Symptom | Likely cause / fix |
|---|---|
| "Add the server URL in Settings." | URL empty or not an `https` URL with a host (plain `http` is rejected). |
| "Add the API token in Settings." | No token in the Keychain yet — paste and Save Token. |
| Test Connection: "Cannot reach the server" | Mac not on the tailnet, or the URL is wrong — check the URL and Tailscale. |
| Test Connection: token rejected (401) | Token is wrong or was rotated on the NAS — paste the current token. |
| "Connection failed" on launch | Same as above; the exact reason is shown under the status line. |
| Copies don't upload | Check the status line: Paused, monitor off (toggle on), or a pending/error state. Push Clipboard uploads the current text directly. |
| History is empty | Entries appear after a copy on any registered device; press Refresh History. |
| Xcode: signing error | Select a development team (any Apple ID) in Signing & Capabilities. |
| Xcode: package resolution error | File → Packages → Resolve Package Versions; the local package is `shared/ClipboardCore`. |
