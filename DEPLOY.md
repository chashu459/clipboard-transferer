# Deployment guide — clipboard-transferer M1 (NAS backend)

Read the section headings: commands are split by **where they run**.
Nothing in this guide is run by the AI assistant — deployment is
Chashu's manual responsibility, and the assistant never accesses the
NAS, Tailscale, SSH, or any secret.

**Tailscale-only access is intended, not proven, until you complete
the verification checklist below on the NAS.** This repo cannot verify
it for you: the claim depends on the compose binding, the Tailscale
Serve configuration, and the absence of a Caddy route / port forward
on your network — all of which only you can check after deploying.

Prerequisites on the NAS: Docker + Docker Compose (OMV Compose plugin
or SSH both work), and Tailscale already installed and up on the OMV
box (`tailscale status` shows the NAS as connected).

---

## [Dev machine] Commands run locally (already done for M1)

These were run on the development machine only, to verify the code
before it is copied to the NAS:

```bash
cd clipboard-transferer/backend
python -m pytest -q          # 53 tests green (see README for setup)
python -c "import yaml; yaml.safe_load(open('../docker-compose.yml'))"  # compose syntax
```

Note: the Docker image is built by GitHub Actions
(`.github/workflows/docker-publish.yml`) on every push to `main` and
published to `ghcr.io/chashu459/clipboard-transferer:latest` — the NAS
pulls that prebuilt image, so no local build is needed anywhere.
The image build is **not** tested locally; the first successful
Actions run is the first real build. Check it is green under the
repo's Actions tab before deploying a new version.

## [NAS] Commands Chashu runs manually on the OMV NAS

### 1. Copy the project to the NAS

Copy the project folder somewhere sensible, e.g.
`/srv/dev-disk-by-label-data/docker/clipboard-transferer`
(via SMB, NFS, or `scp`). Do **not** copy a `.env` file from anywhere
else — create it fresh in step 3. With the prebuilt image, only
`docker-compose.yml` and `.env.example` are strictly required on the
NAS; copy the whole folder anyway so `Dockerfile` and `backend/` are
there as the build source (and the fallback if you ever build from
source instead of pulling).

### 2. Prepare the data directory (first-boot permissions)

The container runs as uid 10001 (`appuser`), and the `./data`
bind-mount shadows the image's `/data` ownership with the host
directory's. If `./data` is root-owned, the container cannot create
the database and fails on first boot. Prepare it before starting:

```bash
cd /srv/dev-disk-by-label-data/docker/clipboard-transferer
mkdir -p data
chown 10001:10001 data
ls -ld data   # expect: drwxr-xr-x ... 10001 10001 data
```

Do **not** `chmod 777 data` as a shortcut. If you use the OMV Compose
plugin instead of SSH, create the `data` folder the same way first
(SSH, or the OMV file browser if it lets you set the owner to uid
10001) — the plugin itself creates project folders as root.

Troubleshooting: if `docker compose logs clipboard` shows
`unable to open database file` or a WAL-creation error on first boot,
stop the container, run the `chown` above, and start again. The
database file itself, once created, is owned by uid 10001 as well.

### 3. Create `.env` with a token you generate yourself

On the NAS, in the project folder:

```bash
cd /srv/dev-disk-by-label-data/docker/clipboard-transferer
cp .env.example .env
openssl rand -hex 32
```

Paste the output of `openssl rand -hex 32` as the value of
`CLIPBOARD_API_TOKEN` in `.env`. The token **must be exactly 64
hexadecimal characters** (256 bits); the server refuses to start with
anything else — short, non-hex, or the `CHANGE_ME_...` placeholder
all fail startup with a clear error, so a forgotten replacement fails
loudly instead of running with a guessable token. Never share the
token with anyone, never paste it into chat, and never commit `.env`
(it is gitignored).

**Shared-token warning:** this one token grants access to all devices
and all clipboard history. If it ever leaks, rotate it: put a fresh
`openssl rand -hex 32` value in `.env`, run
`docker compose up -d` to restart, and update every client — the old
token stops working immediately.

Optional: adjust `MAX_ENTRIES` / `MAX_CONTENT_BYTES` in `.env`.
Keep `ENABLE_API_DOCS=false` on the NAS.

### 4. Pull the prebuilt image from GHCR

The repo is public, so the published image is public too and the NAS
can pull it without logging in:

```bash
docker compose pull
```

If `docker compose pull` reports `denied` / `unauthorized` anyway
(e.g. the package visibility was changed), log in once with a
read-only token you create yourself on github.com — a classic
personal access token with the `read:packages` scope is enough —
then pull again:

```bash
echo <your-read-only-token> | docker login ghcr.io -u chashu459 --password-stdin
docker compose pull
```

Docker stores the login, so this is a one-time step unless the token
is revoked. Never paste the token into chat or commit it anywhere;
it is only a *read* token, but treat it like a secret anyway. If
`docker compose pull` reports the image as not found, the Actions
build has not finished (or has not run) yet — check the repo's
Actions tab and wait for a green run on `main` first.

### 5. Start the service

```bash
docker compose up -d
docker compose ps
docker compose logs -f clipboard
```

Or, in the OMV Compose plugin: Services → Compose → Files → Add,
paste the contents of `docker-compose.yml`, copy the `.env` file in
next to it, then hit Up. (Prepare the `data/` directory per step 2
and log in to GHCR per step 4 first.)

On first start the server runs the Alembic migration
(`alembic upgrade head`): an empty database gets the schema created,
and a pre-Alembic M1 database is stamped at the initial migration
without touching its data. Watch the logs for the Alembic lines; a
migration error there means the container will not serve requests.

### 6. Expose it over Tailscale Serve (the only remote access path)

The compose file binds the host port to loopback only
(`127.0.0.1:8091`), so the service is **not** reachable from the LAN
or the internet directly. Expose it with Tailscale Serve, once, on
the NAS:

```bash
tailscale serve --bg --https=443 http://127.0.0.1:8091
tailscale serve status
```

Clients then use the NAS's Tailnet HTTPS hostname, e.g.
`https://<nas-tailnet-name>/health` — find the name with
`tailscale status` on the NAS (it is the NAS's MagicDNS name, like
`nas.<tailnet>.ts.net`). Traffic gets TLS via Tailscale's certificate
and is only reachable to devices on your tailnet. If Tailscale is
down, the service is unreachable — that fail-closed behaviour is
intended.

Inspect the Serve configuration any time with:

```bash
tailscale serve status
```

Remove it with:

```bash
tailscale serve --https=443 off    # remove just this HTTPS serve config
# or: tailscale serve reset         # remove ALL serve/funnel configs
tailscale serve status              # confirm it is gone
```

### 7. Check health (from the NAS itself)

```bash
curl http://127.0.0.1:8091/health
# expect: {"status":"ok"}
```

---

## Example curl commands (over Tailscale Serve)

Run these from a Mac on the same tailnet. Replace
`$NAS_TAILNET_NAME` with the NAS's Tailnet hostname (see step 6) and
export your token from the NAS `.env` — never type a real token into
a shared doc:

```bash
export NAS_TAILNET_NAME=<nas-tailnet-name>
export CLIPBOARD_API_TOKEN=<token-from-nas-.env>

# Health (no auth needed)
curl https://$NAS_TAILNET_NAME/health

# Register a device (generate the UUID once, keep it stable per device)
DEVICE_ID=$(uuidgen)
curl -X POST https://$NAS_TAILNET_NAME/v1/devices \
  -H "Authorization: Bearer $CLIPBOARD_API_TOKEN" \
  -H 'Content-Type: application/json' \
  -d "{\"id\": \"$DEVICE_ID\", \"name\": \"MacBook\", \"platform\": \"macOS\"}"

# Upload an entry (entry id = fresh UUID per copy event, for idempotency)
ENTRY_ID=$(uuidgen)
curl -X POST https://$NAS_TAILNET_NAME/v1/entries \
  -H "Authorization: Bearer $CLIPBOARD_API_TOKEN" \
  -H 'Content-Type: application/json' \
  -d "{\"id\": \"$ENTRY_ID\", \"device_id\": \"$DEVICE_ID\", \
       \"content\": \"hello from mac\", \
       \"client_created_at\": \"$(date -u +%Y-%m-%dT%H:%M:%SZ)\"}"

# List history, newest first
curl https://$NAS_TAILNET_NAME/v1/entries?limit=20 \
  -H "Authorization: Bearer $CLIPBOARD_API_TOKEN"

# Get / delete one entry
curl https://$NAS_TAILNET_NAME/v1/entries/$ENTRY_ID \
  -H "Authorization: Bearer $CLIPBOARD_API_TOKEN"
curl -X DELETE https://$NAS_TAILNET_NAME/v1/entries/$ENTRY_ID \
  -H "Authorization: Bearer $CLIPBOARD_API_TOKEN"
```

Note: `client_created_at` must include a timezone (`Z` above);
naive timestamps are rejected with 422.

## Verification checklist — Tailscale-only accessibility

Work through every item on the NAS / a Mac. The service is only
"Tailscale-only" once **all** of them pass — do not claim it before
then.

- [ ] `docker compose ps` shows `clipboard-transferer` up (healthy).
- [ ] `curl http://127.0.0.1:8091/health` on the NAS returns `{"status":"ok"}`.
- [ ] `tailscale serve status` on the NAS shows the HTTPS serve
      config pointing at `http://127.0.0.1:8091`.
- [ ] From a Mac on the tailnet,
      `curl https://$NAS_TAILNET_NAME/health` returns `{"status":"ok"}`.
- [ ] From a Mac on the tailnet,
      `curl https://$NAS_TAILNET_NAME/v1/entries` **without** a token
      returns 401, and **with** the token returns 200.
- [ ] `curl https://$NAS_TAILNET_NAME/docs` returns 404 (API docs are
      disabled).
- [ ] **LAN isolation:** from a device on the home LAN that is
      **not** on the tailnet,
      `curl http://<nas-lan-ip>:8091/health` (e.g. `192.168.1.80:8091`)
      **fails to connect**. Also from the NAS itself,
      `curl http://192.168.1.80:8091/health` fails to connect — the
      port is bound to loopback only. If either succeeds, the
      deployment is not Tailscale-only: stop and check the compose
      `ports:` line before going further.
- [ ] No Caddy site block was added for this service (check the Caddyfile).
- [ ] No router port forward was added for port 8091.
- [ ] The service is not reachable from outside the tailnet: there is
      no public DNS name or forwarded port pointing at it.
- [ ] `.env` on the NAS contains a token generated with
      `openssl rand -hex 32` (exactly 64 hex chars, not the
      `CHANGE_ME_...` placeholder) and `.env` is not in the Git repo.
- [ ] Upload an entry from one device, list history from another, and
      confirm the entry appears with the right device name and time.

## Backing up

Use SQLite's online backup — it copies the live database, including
any WAL content, into a consistent snapshot, without stopping the
server. **Do not back up by copying only the live `.db` file:**
entries still sitting in the `-wal` file would be silently lost.

```bash
# Inside the container (no sqlite3 CLI needed on the host):
docker compose exec clipboard python -m app.backup backup \
  /data/clipboard.db /data/clipboard-backup-$(date +%Y%m%d).db
# The backup file lands in ./data/ — copy it somewhere safe:
cp data/clipboard-backup-*.db /path/to/backups/
```

Alternative, if the `sqlite3` CLI is installed on the NAS host:

```bash
sqlite3 data/clipboard.db ".backup 'clipboard-backup-$(date +%Y%m%d).db'"
```

Verify a backup before you need it:
`sqlite3 <backup-file> "PRAGMA integrity_check;"` should print `ok`.

## Restoring

The server must be **stopped** for a restore. The backup is
integrity-checked before anything is replaced, and stale `-wal` /
`-shm` files from the old database are removed (restoring a `.db`
alongside a stale `-wal` can corrupt or resurrect old data).

```bash
docker compose stop clipboard
# Copy the backup file into ./data/ first (via SMB/NFS/scp):
cp /path/to/backups/clipboard-backup-YYYYMMDD.db data/clipboard-backup.db
# Restore inside a throwaway container (runs as uid 10001, so the
# restored file keeps the right ownership):
docker compose run --rm clipboard python -m app.backup restore \
  /data/clipboard-backup.db /data/clipboard.db
rm data/clipboard-backup.db
docker compose up -d
curl http://127.0.0.1:8091/health
curl https://$NAS_TAILNET_NAME/v1/entries?limit=5 \
  -H "Authorization: Bearer $CLIPBOARD_API_TOKEN"   # entries are back
```

Host-side alternative (needs `python3` on the NAS; run from the
project folder, then fix ownership because the copy is root-owned):

```bash
docker compose stop clipboard
rm -f data/clipboard.db data/clipboard.db-wal data/clipboard.db-shm
cp /path/to/backups/clipboard-backup-YYYYMMDD.db data/clipboard.db
chown 10001:10001 data/clipboard.db
docker compose up -d
```

## Updating

- **Update:** every push to `main` builds and publishes a new
  `latest` image automatically. On the NAS, pull it and restart —
  no build step: check the repo's Actions tab shows a green run
  first, then `docker compose pull && docker compose up -d`. Copy
  any new project files over as well (keeping your `.env` and
  `data/`). The server runs Alembic migrations on startup
  automatically; check the logs for the migration lines. Never edit
  a migration that has already run on the NAS, and never downgrade
  the NAS database. If you ever want to build from source instead,
  use the build override:
  `docker compose -f docker-compose.yml -f docker-compose.build.yml up -d --build`.
- **Token rotation:** put a fresh `openssl rand -hex 32` value in
  `.env`, run `docker compose up -d` to restart, and update every
  client. The old token stops working immediately.
- **Logs:** `docker compose logs clipboard` — logs never contain
  clipboard contents, only entry ids, device ids, and content lengths.

## Troubleshooting

- `unable to open database file` / WAL errors on first boot:
  `./data` ownership — see step 2 (`chown 10001:10001 data`).
- Container exits at startup mentioning `CLIPBOARD_API_TOKEN`:
  the token is missing, not 64 hex chars, or still the placeholder —
  regenerate it with `openssl rand -hex 32` (step 3).
- `503 database is busy` on an upload: transient SQLite writer
  contention; the client should retry the upload (same entry UUID —
  the retry is idempotent).
- `docker compose pull` fails with `denied` / `unauthorized`, or
  `manifest unknown`: the image has not been published yet, or the
  package visibility changed. Check the repo's Actions tab for a
  green build on `main` first; if the build is green and it still
  fails, log in to GHCR per step 4 with a token that has
  `read:packages` and pull again.
- Tailscale Serve not reachable: check `tailscale status` (NAS up?)
  and `tailscale serve status` (config present?) on the NAS, and that
  the requesting device is on the same tailnet.
- LAN device *can* reach port 8091: the deployment is not
  Tailscale-only — check the compose `ports:` line is
  `127.0.0.1:8091:8000` and that no other process is serving 8091.
