# Clipboard Transferer — iOS app (M4)

A native iPhone app (SwiftUI, iOS 17+) that shares plain-text
clipboard clips with the Mac app via the M1 FastAPI backend. It uses
the testable `ClipboardCore` SwiftPM package in `../macos/ClipboardCore`
for all shared logic (API client, device identity, history, manual
push/copy, settings, connection test); this target only adds the
Apple-only adapters (UIPasteboard, Keychain, UserDefaults) and the
SwiftUI interface. There is no second implementation of the API
contract.

Sync is asymmetric, as everywhere in this project:

- **Push is explicit.** The clipboard is read only when you tap the
  Paste control on the main screen. Nothing is monitored, polled, or
  uploaded automatically — opening the app uploads nothing.
- **Copy is explicit.** History refresh never touches the clipboard.
  The only way a remote clip reaches this iPhone's clipboard is the
  Copy button in an entry's detail view, and copying never re-uploads.

> **Note: these sources were written on a Linux VM, where iOS code
> cannot be compiled.** The shared core is compiled and unit-tested
> there (`swift test`, 62 tests); the iOS target itself is
> parse-checked only. First real build is in Xcode on your Mac —
> expect the usual first-build fixes (signing, package resolution),
> and paste any compile error back for a fix.

## Layout

```
ios/
  ClipboardTransferer/
    App/
      ClipboardTransfererApp.swift  @main App: WindowGroup + HistoryView.
      AppState.swift                @MainActor ObservableObject: owns the
                                    API client, device registration
                                    (platform "ios"), history + pagination,
                                    explicit push/copy. Rebuilds the
                                    client when URL/token changes.
    Views/
      HistoryView.swift             Main screen: connection status, Push
                                    Clipboard (paste control), shared
                                    history list, pull-to-refresh,
                                    Load more, Settings sheet.
      EntryDetailView.swift         Full text, metadata, explicit Copy.
      SettingsView.swift            Server URL, secure token field,
                                    device name, Test Connection.
      PastePushButton.swift         UIPasteControl wrapper (see
                                    "Clipboard permissions" below).
    Platform/
      Adapters.swift                Apple-only adapters: UIPasteboard,
                                    Keychain token store, UserDefaults
                                    settings/identity stores.
```

No third-party dependencies — Foundation / SwiftUI / UIKit / Security
only. No `.xcodeproj` is committed for iOS; you create it in Xcode
once (recipe below) and it stays on your Mac.

## Create the Xcode project (one time)

1. In Xcode: **File → New → Project → iOS → App**.
   - Product Name: `ClipboardTransferer`
   - Interface: **SwiftUI**, Language: **Swift**
   - Save it into this repo's `ios/` folder, so you get
     `ios/ClipboardTransferer.xcodeproj` next to the sources. (Xcode
     will also create an `ios/ClipboardTransferer/` group folder —
     that's the same folder the sources already live in; if Xcode
     asks about existing files, keep them.)
2. **Delete the template files** Xcode generated
   (`ClipboardTransfererApp.swift` and `ContentView.swift` in the
   navigator — Move to Trash). The real ones are in `App/` and
   `Views/`; keeping the template's would duplicate `@main`.
3. **Drag the source folders in:** drag `App`, `Views`, and `Platform`
   from Finder into the Xcode navigator under the
   `ClipboardTransferer` group. Choose **Create groups** and make
   sure the `ClipboardTransferer` target is ticked.
4. **Add the shared package:** File → Add Package Dependencies →
   **Add Local…** → select `macos/ClipboardCore` in this repo. Then
   in the target's **General → Frameworks, Libraries, and Embedded
   Content**, add the `ClipboardCore` library if Xcode didn't
   automatically.
5. **Deployment target:** target → General → Minimum Deployments →
   **iOS 17.0**.
6. **Bundle identifier:** target → General → Bundle Identifier →
   `com.jiashuwangpersonalteam.ClipboardTransferer`. Keep this exact value forever —
   reinstalls with the same bundle ID preserve settings, the device
   identity, and the Keychain token (see "Free-account signing").
7. **Signing:** target → Signing & Capabilities → tick
   **Automatically manage signing**, Team → your **Personal Team**
   (free Apple ID). No paid entitlements are needed; no App Sandbox
   or capability setup is required for Keychain/network on iOS.
8. Connect the iPhone, select it as the run destination, press
   **⌘R**. First install: on the iPhone, trust the developer profile
   under **Settings → General → VPN & Device Management** if iOS
   asks, then launch again.

## Free-account signing: the 7-day reinstall

With a free Apple account (Personal Team), Apple expires the
provisioning profile after **7 days** and the installed app stops
launching ("…is no longer available" / untrusted-developer style
errors) until you rebuild and reinstall from Xcode — plug in, ⌘R,
done. This repeats weekly, indefinitely; a paid Developer Program
account extends profiles to up to a year.

Reinstalling over the existing app with the same bundle ID
(`com.jiashuwangpersonalteam.ClipboardTransferer`) **preserves everything**: server URL
and device name (UserDefaults), the device UUID (so history
attribution stays stable), and the API token (Keychain). You should
not need to reconfigure after a weekly reinstall. Deleting the app
from the phone first *would* wipe UserDefaults (new device UUID on
next launch) — so always install over, never delete-then-install,
unless you want a fresh identity.

## Configure (first launch)

On first launch the app opens straight into **Settings** (it does
this whenever it isn't configured). Tailscale must be connected on
the iPhone — the server is only reachable over the tailnet.

1. **Server URL** — the backend base URL, e.g.
   `https://nas.<tailnet>.ts.net` (replace `<tailnet>` with the real
   Tailscale tailnet name; no real URL is stored anywhere in this
   repo). Paste it and press **Save URL**. Only `https` is accepted;
   plain `http` is rejected so the token and clips never travel
   unencrypted. Normal TLS validation applies — no trust bypass.
2. **API token** — paste the backend API token and press
   **Save Token**. It is stored only in the iOS Keychain (service
   `com.clipboard-transferer.api-token`, account `api-token`,
   accessibility `AfterFirstUnlockThisDeviceOnly`: readable in
   normal use after the phone's first unlock since boot, with no
   repeated authentication prompts, but never synced to iCloud
   Keychain, excluded from backups, and unable to migrate to another
   device). It is never written to UserDefaults, a file, or a log,
   and never shown again after saving.
3. Press **Test Connection** — it checks `GET /health`, then an
   authenticated request, and reports in plain words: unreachable,
   TLS/certificate failure, token rejected (401), or OK.

Once URL + token are saved, the app registers this iPhone and loads
history. Settings remain available from the gear icon.

## Device registration

On first configured launch the app generates a UUID, persists it in
UserDefaults, and registers via `POST /v1/devices` with platform
`ios` — a separate identity from the Mac's. Later launches reuse the
UUID and re-register (updating `last_seen_at`). The default display
name is the iPhone's local device name (`UIDevice.current.name`;
on current iOS that's the generic model name like "iPhone" without a
special entitlement). Rename it in Settings — renaming keeps the
same UUID. No hardware identifiers are used.

## Using it

- **Browse:** the main screen lists shared history newest first —
  preview, originating device (with a "This iPhone" badge on your
  own pushes), and copy time. It fetches on open, on
  pull-to-refresh, and from the refresh button; **Load more** pages
  further back (50 per page). No background polling.
- **Push:** copy text in any app, open Clipboard Transferer, tap the
  **Paste** control under "Push Clipboard". The current clipboard
  text uploads as a new entry (a fresh event every time, even for
  identical text) and appears at the top of the list. Empty or
  non-text clipboards show "no plain text to push" and upload
  nothing.
- **Copy:** tap an entry to see its full text and metadata, then
  **Copy to Clipboard**. That one write is the only time remote
  content touches this phone's clipboard, and it is not re-uploaded.
- **Status line:** connection state (Not configured / Configured /
  Connected / Connection failed) plus this device's name.

## Clipboard permissions (why the button says "Paste")

Since iOS 16, an app that directly reads `UIPasteboard` content
copied in another app can trigger the system "Allow Paste"
permission prompt. `UIPasteControl` is Apple's prompt-free
alternative: the tap itself is your explicit consent, and the system
hands the app the clipboard's item providers. That's why Push is a
system Paste control rather than a custom button — its label is
fixed by iOS. The app never reads the clipboard at launch, on
refresh, or in the background, so no paste prompts should appear in
normal use. Writing to the clipboard (Copy) needs no permission.

One consequence: Push can only send what the paste control delivers
— plain text. Images, files, and rich content are not shared
(plain-text-only is a project-wide limitation).

## Limitations (M4)

- Plain text only.
- No offline cache, no persistent retry queue, no background sync —
  a failed push shows an error and you push again (M3, deferred).
- No Share Sheet extension, widget, or Shortcuts integration (M5,
  deferred). Push requires opening the app.
- History is fetched fresh from the server; with Tailscale off or
  the NAS unreachable, the list shows an error instead of stale data.
- No token-rotation UI — paste a new token in Settings if the server
  token is rotated.
- Free-account installs expire every 7 days (see above).

## Troubleshooting

| Symptom | Likely cause / fix |
|---|---|
| Settings opens on every launch | URL or token missing/invalid — save both; URL must be `https`. |
| "Cannot reach the server" | Tailscale not connected on the iPhone, or wrong URL. Check the Tailscale app, then Test Connection. |
| TLS/certificate failure | URL isn't the Tailscale Serve HTTPS endpoint — recheck the hostname. |
| Token rejected (401) | Token wrong or rotated on the NAS — paste the current token. |
| "No plain text to push" | Clipboard is empty or holds an image/files. Copy text first. |
| App won't launch after ~a week | Free-account profile expired — reinstall from Xcode (⌘R), don't delete the app first. |
| Xcode: signing error | Select your Personal Team in Signing & Capabilities; keep bundle ID `com.jiashuwangpersonalteam.ClipboardTransferer`. |
| Xcode: package resolution error | Re-add the local package `macos/ClipboardCore` (File → Add Package Dependencies → Add Local…). |
| Duplicate `@main` error | The Xcode template `ClipboardTransfererApp.swift`/`ContentView.swift` weren't deleted (step 2). |
