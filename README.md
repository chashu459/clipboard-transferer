# clipboard-transferer

Private, self-hosted plain-text clipboard sharing between MacBooks and
iPhone. The backend runs on an OpenMediaVault NAS, intended to be
reachable only over a private Tailscale network (see DEPLOY.md —
Tailscale-only access is a deployment property that must be verified
on the NAS; it is not proven by this repo alone).

Sync is asymmetric by design:

- Mac clients **automatically upload** new plain-text clipboard content.
- Nothing is ever pushed to a local clipboard automatically. Receiving
  always requires the user to open the app, refresh history, pick an
  entry, and explicitly copy it.
- Manual push is also supported for when automatic monitoring is off.

M1 is the NAS backend. M2 adds the macOS menu bar app and M4 the
native iOS app (M3 reliability work is deferred); eventually a
Windows client — all against the same API.

## Layout

```
backend/app/          FastAPI app (main, config, database, models, schemas,
                      auth, backup)
backend/alembic/      Alembic migrations (0001_initial matches the M1 schema)
backend/alembic.ini   Alembic CLI config (server migrates on startup itself)
backend/tests/        pytest suite (TestClient, file-DB migration probes,
                      backup/restore, real-server concurrency tests)
Dockerfile            python:3.12-slim, non-root (uid 10001), uvicorn on :8000
compose.yaml          service `clipboard`, 127.0.0.1:8091 only, named volume
                      `clipboard-data`; pulls
                      `ghcr.io/chashu459/clipboard-transferer:latest`
compose.build.yaml    local-build override (adds `build: .`)
.github/workflows/    `docker-image.yml` builds + publishes that image to
                      GHCR on every push to main (see DEPLOY.md)
.env.example          placeholder config — copy to .env on the NAS only
DEPLOY.md             deployment guide + verification checklist
shared/ClipboardCore/  SwiftPM package: all testable M2 client logic
                      (API client, monitor, history, settings).
                      Foundation-only; builds and tests on Linux.
macos/ClipboardTransferer/  Xcode app target: native macOS menu-bar app
                      (SwiftUI MenuBarExtra + popover). Apple-only
                      adapters (NSPasteboard, Keychain, UserDefaults).
macos/ClipboardTransferer.xcodeproj/  Hand-written Xcode project (macOS 14+,
                      Swift 6, no App Sandbox). See macos/README.md.
ios/ClipboardTransferer/  Native iOS app sources (SwiftUI, iOS 17+):
                      App/ Views/ Platform/. No committed .xcodeproj —
                      create it in Xcode per ios/README.md. Shares
                      shared/ClipboardCore with the Mac app.
ios/README.md         iOS build/configure/usage docs, incl. the
                      free-account 7-day reinstall.
```

## macOS client (M2)

The native menu-bar app lives in `macos/` — full build, configuration,
and usage docs are in [macos/README.md](macos/README.md). In short:

- **Build on a Mac** (Xcode 16+): `xcodebuild -project macos/ClipboardTransferer.xcodeproj -target ClipboardTransferer -configuration Debug build`, or open the project in Xcode and press ⌘R. The Xcode project was hand-written on Linux and has never been built — first build on a Mac may need a development team selected and the local package re-resolved.
- **Test the logic anywhere:** `cd shared/ClipboardCore && swift test` (62 tests; needs a Swift 6 toolchain, e.g. from swift.org). Integration tests against a locally-run backend are env-gated — see `shared/ClipboardCore/Tests/ClipboardCoreTests/IntegrationTests.swift`.
- **Configure in the app:** server base URL (the Tailscale Serve HTTPS endpoint) and API token. The token lives only in the macOS Keychain (service `com.clipboard-transferer.api-token`); settings and the device UUID live in UserDefaults.
- **Behaviour:** polls the pasteboard every ~400 ms and auto-uploads new plain-text copies; remote content is never applied automatically — refresh history, pick an entry, Copy. Pause/resume and manual Push are in the popover.
- **Limitations:** plain text only; no offline cache and no retry queue (M3); monitoring starts when the popover is first opened, not at login.

## iOS client (M4)

The native iPhone app lives in `ios/` — full Xcode setup,
configuration, and usage docs are in [ios/README.md](ios/README.md).
In short:

- **Build on a Mac** (Xcode 16+, iOS 17+): create the Xcode project
  around the committed sources per the recipe in ios/README.md
  (bundle ID `com.clipboard-transferer.ios`, Personal Team signing,
  local package `shared/ClipboardCore`). Free-account installs expire
  after 7 days and need a weekly reinstall from Xcode; settings,
  device identity, and the Keychain token survive it.
- **Behaviour:** browse shared history (fetch on open / pull-to-refresh
  / Refresh, paginated), push the current clipboard explicitly via a
  system `UIPasteControl` (prompt-free paste access), copy a remote
  entry only from its detail view. No monitoring, no polling, no
  automatic upload or download.
- **Configure in the app:** server base URL (https only) and API
  token; the token lives only in the iOS Keychain
  (`AfterFirstUnlockThisDeviceOnly`). Registers as its own device,
  platform `ios`.
- **Limitations:** plain text only; no offline cache/retry queue
  (M3); no Share Sheet/widget/Shortcuts yet (M5).

## API

All endpoints except `GET /health` require
`Authorization: Bearer <CLIPBOARD_API_TOKEN>` (401 otherwise).
Timestamps are UTC ISO-8601. History is newest-first, paginated.
Interactive API docs (`/docs`, `/redoc`, `/openapi.json`) are
**disabled by default**; set `ENABLE_API_DOCS=true` for local
development only, never on the NAS.

| Method | Path | Notes |
| --- | --- | --- |
| GET | `/health` | Unauthenticated, `{"status": "ok"}` |
| GET | `/v1/devices` | List registered devices |
| POST | `/v1/devices` | Register / re-register `{id, name, platform}`; 201 new, 200 existing |
| GET | `/v1/entries?limit=50&offset=0` | Pinned first, then newest-first; limit 1–100, default 50 |
| POST | `/v1/entries` | Consecutive duplicate of newest entry returns it (200) instead of inserting |
| POST | `/v1/entries` | `{id, device_id, content, client_created_at}`; repeated UUID with identical device/content/timestamp returns the existing entry (200), no duplicate; same UUID with different device, content, or timestamp → 409; unknown `device_id` → 400; oversize content → 413 |
| GET | `/v1/entries/{id}` | 404 if missing |
| PATCH | `/v1/entries/{id}` | `{"pinned": true/false}`; returns the updated entry, 404 if missing |
| DELETE | `/v1/entries/{id}` | 204, 404 if missing |
| DELETE | `/v1/entries` | Clear all history, pinned included; 204 |

`client_created_at` must be timezone-aware (e.g. `...Z`); naive
timestamps are rejected (422), aware timestamps are normalised to
UTC, and timestamps more than 24 hours in the future are rejected
(422). Unpinned entries are pruned to `MAX_ENTRIES` (default 100) by a single
deterministic DELETE in the same transaction as the insert. Pinned
entries are exempt from pruning and do not count toward the limit. Identical
content is kept as separate entries — only a repeated entry UUID
deduplicates. Clipboard contents are never logged; logs carry only
entry id, device id, and content length.

## Security model (read this)

- The container binds **loopback only** (`127.0.0.1:8091`). Clients
  reach it over Tailscale via `tailscale serve` (HTTPS on the NAS's
  Tailnet hostname). There is no Caddy route and no router port
  forward. Verify LAN isolation after deployment (DEPLOY.md).
- **One shared token grants access to all devices and all clipboard
  history.** Any holder of `CLIPBOARD_API_TOKEN` can register any
  device, upload as any device, and read/delete every entry. That is
  an accepted M1 limitation; per-device auth is not implemented.
  If the token leaks, rotate it everywhere: change `.env` on the NAS,
  restart the container, and update every client — the old token
  stops working immediately.

## Local development

```bash
cd clipboard-transferer
python3 -m venv .venv
source .venv/bin/activate
pip install -r backend/requirements-dev.txt

# Run the server locally (from the backend/ directory):
cd backend
CLIPBOARD_API_TOKEN=abababababababababababababababababababababababababababababababab \
  DATABASE_URL=sqlite:///./clipboard.db \
  uvicorn app.main:app --reload --port 8000

# Run the tests (from the backend/ directory):
cd backend
python -m pytest -q
```

The token above is `"ab" * 32` — a clearly fake, format-valid test
token (64 hex chars), never a real secret. The server refuses to
start without a valid 64-hex token. Do not put a real token in any
file in this repo; `.env` is gitignored and is only created on the
NAS (see DEPLOY.md).

## Configuration

Settings are read once at startup; changing any of them requires a
container restart.

| Variable | Default | Notes |
| --- | --- | --- |
| `CLIPBOARD_API_TOKEN` | — (required) | Exactly 64 hex chars (256 bits); generate with `openssl rand -hex 32`. Short, non-hex, or placeholder values fail startup. |
| `DATABASE_URL` | `sqlite:////data/clipboard.db` | SQLite only; other URLs fail startup. Locally use `sqlite:///./clipboard.db`. |
| `MAX_ENTRIES` | `100` | Retention limit for unpinned entries, allowed 1–100000. |
| `MAX_CONTENT_BYTES` | `102400` | Max entry size in UTF-8 bytes, allowed 1024–10485760. Content also has a 200,000-character schema limit. |
| `ENABLE_API_DOCS` | `false` | `true` enables `/docs`, `/redoc`, `/openapi.json` (local dev only). |

SQLite runs in WAL mode with `busy_timeout` 10,000 ms. The database
file lives in a named Docker volume (`clipboard-data`) and is never
shared over SMB. On shutdown the server checkpoints the WAL
(`PRAGMA wal_checkpoint(TRUNCATE)`) and disposes the engine.

## Database migrations

Schema changes are managed by Alembic (`backend/alembic/`). The
server runs `alembic upgrade head` on startup, so deploying a new
version migrates the database automatically. A pre-Alembic M1
database (tables created by `create_all`, no version row) is stamped
at the initial migration on first startup — its schema matches
`0001_initial` exactly and its data is untouched.

To add a migration (development machine):

```bash
cd backend
alembic revision --autogenerate -m "describe the change"
# Review the generated file in alembic/versions/ carefully, then:
alembic upgrade head   # applies it to your local dev DB
```

Never edit a migration that has already run on the NAS. Downgrades
(`alembic downgrade`) are for development databases only — do not
downgrade the NAS database.

## Backup and restore

Back up with SQLite's online backup API — it copies a live database,
including WAL content, into a consistent snapshot. Never back up by
copying only the live `.db` file (entries still in the `-wal` file
would be lost). Full procedure, including restore, is in DEPLOY.md;
the helper is `backend/app/backup.py`
(`python -m app.backup backup <src> <dest>` /
`python -m app.backup restore <backup> <dest>`).
