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
  Paste button on the main screen. Nothing is monitored, polled, or
  uploaded automatically — opening the app uploads nothing. The
  Share Extension and the Push Text shortcut likewise upload only
  what you explicitly hand them.
- **Copy is explicit.** History refresh never touches the clipboard.
  The only way a remote clip reaches this iPhone's clipboard is the
  Copy button in an entry's detail view, and copying never re-uploads.
  The Latest Clip shortcut returns text as a value; it never writes
  the clipboard.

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
                                    Clipboard (paste button), shared
                                    history list + device filter,
                                    pull-to-refresh, Load more,
                                    Settings sheet.
      EntryDetailView.swift         Full text, metadata, explicit Copy.
      SettingsView.swift            Server URL, secure token field,
                                    device name, Test Connection.
      PastePushButton.swift         SwiftUI PasteButton (see
                                    "Clipboard permissions" below).
    AppIntents/
      ClipboardIntents.swift        Push Text + Latest Clip App
                                    Intents and their App Shortcuts.
  Shared/                           Member of BOTH the app target and
                                    the Share Extension target.
    Adapters.swift                  Apple-only adapters: UIPasteboard,
                                    Keychain token store, App Group
                                    UserDefaults settings/identity
                                    stores (+ one-time migration).
    SharedClient.swift              One-shot client for the extension
                                    and intents: builds the API client
                                    from shared config, registers as
                                    this iPhone, pushes/fetches.
  ShareExtension/
    ShareViewController.swift       Extension entry point + share model:
                                    extracts text/URL, explicit Push.
    ShareView.swift                 Share sheet UI: preview, Push,
                                    progress, success/error.
```

No third-party dependencies — Foundation / SwiftUI / UIKit /
AppIntents / Security only. No `.xcodeproj` is committed for iOS;
you create it (and the Share Extension target) in Xcode once
(recipes below) and it stays on your Mac.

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
3. **Drag the source folders in:** drag `App`, `Views`, and
   `AppIntents` from `ios/ClipboardTransferer/`, plus `ios/Shared`,
   from Finder into the Xcode navigator. Choose **Create groups**
   and make sure the `ClipboardTransferer` target is ticked for all
   of them. (`Shared` joins the Share Extension target too, later —
   see "Add the Share Extension target".)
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
   (free Apple ID). No paid entitlements are needed. The App Groups
   and Keychain Sharing capabilities are added with the Share
   Extension (below); the app alone works without them.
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

   **Token re-paste after adding the Share Extension:** enabling
   Keychain Sharing changes which Keychain access group is the
   default, and a token saved before that may become invisible to
   the app (it will look unconfigured). Paste the token once more
   and press Save Token — that stores it in the shared group both
   the app and the extension read. One-time only.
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

## Updating an existing checkout (adapters moved)

`Adapters.swift` moved from `ios/ClipboardTransferer/Platform/` to
`ios/Shared/` so the extension can compile the same file. After
pulling, verify and tidy up:

```bash
git pull
ls ios/Shared ios/ShareExtension   # Adapters.swift, SharedClient.swift, …
```

In Xcode, if the old `Platform` group shows red (missing file),
delete that group reference. Then drag `ios/Shared` into the
navigator with the `ClipboardTransferer` target ticked (it joins
the extension target in step 5 below). Build the app once before
creating the extension target — it should behave exactly as before,
with your existing URL/identity migrated into the App Group suite
once the capability is enabled.

## Add the Share Extension target (one time)

This makes Clipboard Transferer appear in the iOS share sheet, so
you can share text or a link from Safari/Notes/anywhere straight
into shared history. The extension reads the same configuration as
the app via an App Group (settings + device identity) and a shared
Keychain access group (token), and pushes as this same iPhone.

1. **Create the target:** File → New → Target → **Share Extension**.
   - Product Name: `ShareExtension`
   - Embed in Application: `ClipboardTransferer`
   - If Xcode offers to activate the scheme, either choice is fine;
     run the app scheme for normal use.
2. **Bundle identifier:** select the new `ShareExtension` target →
   General → Bundle Identifier →
   `com.jiashuwangpersonalteam.ClipboardTransferer.ShareExtension`.
   Deployment target iOS 17.0, signing: Automatically manage
   signing + your Personal Team, same as the app.
3. **Delete the template sources:** Xcode generates a
   `ShareViewController.swift` and `MainInterface.storyboard` in a
   `ShareExtension` group. Delete both (Move to Trash) — the real
   sources are in `ios/ShareExtension/`.
4. **Drag the real sources in:** drag `ios/ShareExtension` from
   Finder into the navigator. Create groups; tick **only** the
   `ShareExtension` target.
5. **Share the shared code:** select the `Shared` group (or its two
   files) in the navigator and, in the File Inspector's Target
   Membership, tick **both** `ClipboardTransferer` and
   `ShareExtension`. This is the step that's easy to miss — without
   it the extension won't compile (`SharedClient` not found).
6. **Add the package to the extension:** select the `ShareExtension`
   target → General → Frameworks, Libraries, and Embedded Content →
   **+** → `ClipboardCore` (the local package already added for the
   app).
7. **Point the extension at the code, not a storyboard:** select
   the `ShareExtension` target → Info tab → expand
   `NSExtension` → set `NSExtensionPrincipalClass` to
   `$(PRODUCT_MODULE_NAME).ShareViewController`, and delete the
   `NSExtensionMainStoryboard` entry if present.
8. **Activation rules** (same Info tab, inside `NSExtension` →
   `NSExtensionAttributes` → `NSExtensionActivationRule`): replace
   whatever the template generated with a dictionary containing
   exactly:
   - `NSExtensionActivationSupportsText` = `YES` (Boolean)
   - `NSExtensionActivationSupportsWebURLWithMaxCount` = `1` (Number)

   That offers the extension for text and single-URL shares only.
9. **App Groups capability, both targets:** for the app target
   *and* the extension target: Signing & Capabilities → **+ Capability**
   → **App Groups** → **+** → add
   `group.com.jiashuwangpersonalteam.ClipboardTransferer` and make
   sure it's ticked on both. (This exact string is the
   `SharedStorage.appGroupID` constant in `ios/Shared/Adapters.swift`.)
10. **Keychain Sharing capability, both targets:** Signing &
    Capabilities → **+ Capability** → **Keychain Sharing**. Leave
    the default access group Xcode creates; it must be the same
    group on both targets. No group string is hardcoded in code —
    both processes use their first entitled group.
11. **Build and run the app once** (⌘R, app scheme) before using
    the share sheet. That first run migrates your existing server
    URL + device identity into the App Group. If Settings then
    shows the token as missing, paste it once more and Save Token —
    see the token note under "Configure" — that saves it into the
    shared Keychain group the extension can read.

Then, in any app: Share → **Clipboard Transferer** → preview →
**Push**. Success dismisses the sheet; errors (Tailscale off, token
rejected, …) show in plain words with a Try Again button. Opening
the sheet uploads nothing; Cancel uploads nothing. If the app was
never configured, the sheet says to open the app and set up
Settings first.

Free-account note: the extension is signed with the same expiring
profile as the app — the weekly ⌘R reinstall refreshes both. If
the share target vanishes after ~a week, that's the expiry, not a
bug.

## Add the Controls target (one time, iOS 18+)

Two Control Center controls: **Push Clipboard** (uploads this
iPhone's clipboard text on tap) and **Copy Latest Clip** (puts the
newest shared entry on this iPhone's clipboard on tap). Code is
ready in `ios/ClipboardControls/ClipboardControls.swift` (the
controls) and `ios/Shared/ControlIntents.swift` (the intents);
the widget extension target itself must be created in Xcode once:

1. **Create the target:** File → New → Target → **Widget
   Extension**. Product name `ClipboardControls`, embed in the
   ClipboardTransferer app. Uncheck "Include Configuration App
   Intent" and "Include Live Activity" if offered. Bundle ID
   should end up `com.jiashuwangpersonalteam.ClipboardTransferer.ClipboardControls`.
2. **Deployment target:** set the ClipboardControls target's iOS
   deployment target to **18.0** (controls don't exist before 18).
3. **Replace template sources:** delete the template Swift files
   Xcode generated in the new `ClipboardControls` folder (keep
   its `Info.plist` and asset catalog). Then add the repo's
   `ios/ClipboardControls/ClipboardControls.swift` to the
   project **referenced in place** (Add Files, "Copy items" off),
   with target membership = ClipboardControls only.
4. **Shared sources:** add `ios/Shared/ControlIntents.swift`
   referenced in place with membership in **both** the app and
   ClipboardControls targets. For `ios/Shared/Adapters.swift`
   and `ios/Shared/SharedClient.swift` (already in the app and
   Share Extension), also tick ClipboardControls membership.
5. **Package:** link the **ClipboardCore** package product to
   the ClipboardControls target (target → General → Frameworks,
   Libraries, and Embedded Content, or the package's target
   membership).
6. **Capabilities:** on ClipboardControls, add **App Groups**
   (`group.com.jiashuwangpersonalteam.ClipboardTransferer`) and
   **Keychain Sharing** (same group) — identical to the Share
   Extension, so the intents read the same settings and token.
7. **Build and add:** build/run the app target on the phone,
   then edit Control Center (long-press → Add a Control) and add
   "Push Clipboard" and "Copy Latest Clip".

Unknown until tested on device: reading the pasteboard from the
Push intent may trigger the iOS paste-permission prompt. If it
denies the read, the control reports "No clipboard text to push"
and uploads nothing.

## App Shortcuts (Push Text / Latest Clip)

No extra target: the intents live in the app
(`ios/ClipboardTransferer/AppIntents/`). Once the app has run on
the phone, two actions appear in the Shortcuts app, Spotlight,
Siri, and the Action button picker:

- **Push Text** — "Push text to Clipboard Transferer". Takes the
  text as a parameter (a Shortcuts workflow can feed it clipboard
  contents, a variable, dictated text, …) and uploads it as this
  iPhone. It deliberately does not read the clipboard itself, so
  no paste-permission prompt.
- **Latest Clip** — "Latest clip from Clipboard Transferer".
  Returns the newest shared entry's text as the result value (for
  chaining in workflows) and shows it in the dialog. It never
  writes your clipboard — copying remains the explicit Copy button
  in the app.

Both need the app configured (URL + token) and Tailscale connected;
otherwise they fail with a plain-words message instead of opening
the app.

## Clipboard permissions (why the button says "Paste")

Since iOS 16, an app that directly reads `UIPasteboard` content
copied in another app can trigger the system "Allow Paste"
permission prompt. SwiftUI's `PasteButton` (the system paste
control) is Apple's prompt-free alternative: the tap itself is your
explicit consent, and the system hands the app the clipboard text.
That's why Push is a system Paste button rather than a custom
button — its label is fixed by iOS. The app never reads the
clipboard at launch, on refresh, or in the background, so no paste
prompts should appear in normal use. Writing to the clipboard
(Copy) needs no permission. The share extension and shortcuts
never touch the clipboard at all.

One consequence: Push can only send what the paste button delivers
— plain text. Images, files, and rich content are not shared
(plain-text-only is a project-wide limitation).

## Limitations

- Plain text only. The share extension accepts text and single web
  URLs (uploaded as the URL string); images/files are not offered.
- No offline cache, no persistent retry queue, no background sync —
  a failed push shows an error and you push again (M3, deferred).
- No widget (M5, deferred). Push from the clipboard requires
  opening the app; sharing and the Push Text shortcut don't.
- History is fetched fresh from the server; with Tailscale off or
  the NAS unreachable, the list shows an error instead of stale data.
- No token-rotation UI — paste a new token in Settings if the server
  token is rotated.
- Free-account installs expire every 7 days, share extension
  included (see above).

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
| Extension: `SharedClient` / `SharedStorage` not found | `ios/Shared` isn't a member of the ShareExtension target (extension recipe step 5). |
| Extension: `ClipboardCore` not found | Package not added to the ShareExtension target (extension recipe step 6). |
| Share sheet says "isn't set up yet" | Open the app once after updating (migrates config into the App Group); re-paste the token if Settings shows it missing. |
| App missing from share sheet | Activation rule keys wrong, or the 7-day profile expired — check recipe step 8, then reinstall (⌘R). |
| Shortcuts actions missing | Run the app once on the phone so iOS registers the App Shortcuts. |
