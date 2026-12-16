"""Clipboard-transferer backend (M1).

Private, self-hosted clipboard history. Asymmetric sync: clients upload
automatically, retrieval is always explicit. No WebSockets, no CORS
(no browser client in M1).

Network exposure: the container listens on 0.0.0.0:8000 inside Docker,
but docker-compose.yml binds the host port to 127.0.0.1 only. Clients
reach it over Tailscale via `tailscale serve` (HTTPS on the NAS's
Tailnet hostname) — see DEPLOY.md. Tailscale-only accessibility is
intended, not proven here: it must be verified on the NAS after
deployment (LAN-isolation checklist in DEPLOY.md).

Auth: a single shared bearer token (CLIPBOARD_API_TOKEN) grants access
to ALL devices and ALL clipboard history. That is an accepted M1
limitation, documented in README.md/DEPLOY.md: if the token leaks,
rotate it everywhere (change .env on the NAS, restart, update every
client). Per-device auth is not implemented.

Never log clipboard contents: logs carry only entry id, device id and
content length.
"""

import logging
import time
from contextlib import asynccontextmanager
from datetime import datetime, timezone

from fastapi import Depends, FastAPI, HTTPException, Query, Response
from sqlalchemy import asc, text
from sqlalchemy.exc import IntegrityError, OperationalError
from sqlalchemy.orm import Session

from .auth import require_auth
from .config import settings
from .database import get_db, init_db, shutdown_db
from .models import Device, Entry
from .schemas import DeviceCreate, DeviceOut, EntryCreate, EntryOut, EntryPatch

logger = logging.getLogger("clipboard-transferer")
logging.basicConfig(level=logging.INFO)


@asynccontextmanager
async def lifespan(_app: FastAPI):
    init_db()
    yield
    shutdown_db()


# API docs are disabled by default (production). Enable only for local
# development with ENABLE_API_DOCS=1 — never on the NAS.
app = FastAPI(
    title="clipboard-transferer",
    lifespan=lifespan,
    docs_url="/docs" if settings.enable_api_docs else None,
    redoc_url="/redoc" if settings.enable_api_docs else None,
    openapi_url="/openapi.json" if settings.enable_api_docs else None,
)


def _utcnow() -> datetime:
    return datetime.now(timezone.utc)


def _as_utc(value: datetime) -> datetime:
    """Normalise a stored timestamp to UTC-aware. SQLite returns naive
    datetimes for DateTime(timezone=True) columns; treat naive values
    as UTC (they were written as UTC)."""
    if value.tzinfo is None:
        return value.replace(tzinfo=timezone.utc)
    return value.astimezone(timezone.utc)


def _payload_matches(existing: Entry, payload: EntryCreate) -> bool:
    """True when a repeated UUID is a genuine retry of the same copy
    event: same device, same content, same client timestamp."""
    return (
        existing.device_id == str(payload.device_id)
        and existing.content == payload.content
        and _as_utc(existing.client_created_at)
        == _as_utc(payload.client_created_at)
    )


@app.get("/health")
def health():
    return {"status": "ok"}


# --- Devices ---------------------------------------------------------------

@app.get("/v1/devices", response_model=list[DeviceOut])
def list_devices(
    db: Session = Depends(get_db), _auth: None = Depends(require_auth)
):
    devices = db.query(Device).order_by(asc(Device.registered_at)).all()
    return devices


@app.post("/v1/devices", response_model=DeviceOut)
def register_device(
    payload: DeviceCreate,
    response: Response,
    db: Session = Depends(get_db),
    _auth: None = Depends(require_auth),
):
    now = _utcnow()
    device = db.get(Device, str(payload.id))
    if device is None:
        device = Device(
            id=str(payload.id),
            name=payload.name,
            platform=payload.platform,
            registered_at=now,
            last_seen_at=now,
        )
        db.add(device)
        response.status_code = 201
    else:
        device.name = payload.name
        device.platform = payload.platform
        device.last_seen_at = now
        response.status_code = 200
    db.commit()
    db.refresh(device)
    logger.info("device registered device_id=%s name=%s", device.id, device.name)
    return device


# --- Entries ---------------------------------------------------------------

def _prune_to_retention(db: Session) -> None:
    """Delete oldest unpinned entries so only MAX_ENTRIES unpinned
    entries remain, in a single deterministic DELETE. Pinned entries
    are exempt and do not count toward the limit. Runs inside the
    caller's transaction (the insert is flushed first so the new row
    is visible to it). A single statement is concurrency-safe: unlike
    count-then-delete, two concurrent transactions cannot both
    observe "no excess" and leave the table over the limit after both
    commit."""
    db.flush()
    result = db.execute(
        text(
            "DELETE FROM entries WHERE pinned = 0 AND id NOT IN ("
            "SELECT id FROM entries WHERE pinned = 0 "
            "ORDER BY server_received_at DESC, id DESC LIMIT :limit)"
        ),
        {"limit": settings.max_entries},
    )
    if result.rowcount:
        logger.info(
            "pruned %d entries, retention=%d",
            result.rowcount,
            settings.max_entries,
        )


@app.get("/v1/entries", response_model=list[EntryOut])
def list_entries(
    limit: int = Query(default=50, ge=1, le=100),
    offset: int = Query(default=0, ge=0),
    db: Session = Depends(get_db),
    _auth: None = Depends(require_auth),
):
    entries = (
        db.query(Entry)
        .order_by(
            Entry.pinned.desc(),
            Entry.server_received_at.desc(),
            Entry.id.desc(),
        )
        .offset(offset)
        .limit(limit)
        .all()
    )
    return entries


@app.post("/v1/entries", response_model=EntryOut)
def create_entry(
    payload: EntryCreate,
    response: Response,
    db: Session = Depends(get_db),
    _auth: None = Depends(require_auth),
):
    # Idempotency lookup FIRST, before the size check: a retry of an
    # existing entry must return the stored entry (200) or a 409 on a
    # payload mismatch even if the size limit has since been lowered.
    # Only genuinely new entries are subject to the size limit.
    existing = db.get(Entry, str(payload.id))
    if existing is not None:
        if not _payload_matches(existing, payload):
            raise HTTPException(
                status_code=409,
                detail="entry id already exists with different device, "
                "content, or timestamp",
            )
        # Capture the response values before committing the last_seen
        # update: the commit expires ORM attributes, and a concurrent
        # retention prune could delete this row before serialization.
        result = EntryOut(
            id=existing.id,
            device_id=existing.device_id,
            content=existing.content,
            client_created_at=_as_utc(existing.client_created_at),
            server_received_at=_as_utc(existing.server_received_at),
            pinned=bool(existing.pinned),
        )
        device = db.get(Device, str(payload.device_id))
        if device is not None:
            device.last_seen_at = _utcnow()
            db.commit()
        response.status_code = 200
        return result

    content_bytes = len(payload.content.encode("utf-8"))
    if content_bytes > settings.max_content_bytes:
        raise HTTPException(
            status_code=413,
            detail=f"content exceeds {settings.max_content_bytes} bytes",
        )

    device = db.get(Device, str(payload.device_id))
    if device is None:
        raise HTTPException(status_code=400, detail="unknown device_id")

    # Consecutive-duplicate guard: if the newest entry already holds
    # exactly this content (from any device), return it instead of
    # inserting a second copy. Re-pushing older content after other
    # entries have landed still creates a fresh entry.
    newest = (
        db.query(Entry)
        .order_by(Entry.server_received_at.desc(), Entry.id.desc())
        .first()
    )
    if newest is not None and newest.content == payload.content:
        result = EntryOut(
            id=newest.id,
            device_id=newest.device_id,
            content=newest.content,
            client_created_at=_as_utc(newest.client_created_at),
            server_received_at=_as_utc(newest.server_received_at),
            pinned=bool(newest.pinned),
        )
        device.last_seen_at = _utcnow()
        db.commit()
        response.status_code = 200
        return result

    # Insert with bounded retries. Two concurrent uploads of the same
    # UUID can both pass the lookup above and then collide on the
    # primary key: the loser gets an IntegrityError, rolls back, and
    # re-fetches the winner's row instead of returning a 500. A
    # transient "database is locked" (SQLite single-writer lock) is
    # retried twice with short backoff, then reported as 503.
    entry = None
    server_ts = None
    for attempt in range(3):
        entry = Entry(
            id=str(payload.id),
            device_id=str(payload.device_id),
            content=payload.content,
            client_created_at=payload.client_created_at,
            server_received_at=_utcnow(),
        )
        db.add(entry)
        device.last_seen_at = entry.server_received_at
        # Capture the response values before committing: the commit
        # expires ORM attributes, and a concurrent retention prune may
        # already have deleted this row by the time we respond.
        server_ts = entry.server_received_at
        try:
            _prune_to_retention(db)
            db.commit()
            break
        except IntegrityError:
            db.rollback()
            existing = db.get(Entry, str(payload.id))
            if existing is None:
                raise
            if not _payload_matches(existing, payload):
                raise HTTPException(
                    status_code=409,
                    detail="entry id already exists with different device, "
                    "content, or timestamp",
                )
            result = EntryOut(
                id=existing.id,
                device_id=existing.device_id,
                content=existing.content,
                client_created_at=_as_utc(existing.client_created_at),
                server_received_at=_as_utc(existing.server_received_at),
                pinned=bool(existing.pinned),
            )
            retry_device = db.get(Device, str(payload.device_id))
            if retry_device is not None:
                retry_device.last_seen_at = _utcnow()
                db.commit()
            response.status_code = 200
            return result
        except OperationalError as exc:
            db.rollback()
            if "locked" in str(exc).lower() and attempt < 2:
                time.sleep(0.05 * (attempt + 1))
                continue
            raise HTTPException(
                status_code=503,
                detail="database is busy, retry the upload",
            ) from exc
    assert entry is not None and server_ts is not None
    # Return from values captured before the commit, not by refreshing
    # the ORM object: a concurrent retention prune may already have
    # deleted this row, and db.refresh() would then raise
    # InvalidRequestError (HTTP 500) for an upload that succeeded.
    result = EntryOut(
        id=payload.id,
        device_id=payload.device_id,
        content=payload.content,
        client_created_at=_as_utc(payload.client_created_at),
        server_received_at=_as_utc(server_ts),
        pinned=False,
    )
    response.status_code = 201
    # Log from the payload values, not the ORM object: the entry may
    # already have been pruned by a concurrent insert, and touching
    # its expired attributes would raise ObjectDeletedError.
    logger.info(
        "entry created entry_id=%s device_id=%s content_bytes=%d",
        payload.id,
        payload.device_id,
        content_bytes,
    )
    return result


@app.get("/v1/entries/{entry_id}", response_model=EntryOut)
def get_entry(
    entry_id: str,
    db: Session = Depends(get_db),
    _auth: None = Depends(require_auth),
):
    entry = db.get(Entry, entry_id)
    if entry is None:
        raise HTTPException(status_code=404, detail="entry not found")
    return entry


@app.delete("/v1/entries", status_code=204)
def clear_entries(
    db: Session = Depends(get_db),
    _auth: None = Depends(require_auth),
):
    """Delete every entry, pinned included (explicit clear action)."""
    deleted = db.query(Entry).delete()
    db.commit()
    logger.info("entries cleared count=%d", deleted)
    return Response(status_code=204)


@app.patch("/v1/entries/{entry_id}", response_model=EntryOut)
def patch_entry(
    entry_id: str,
    payload: EntryPatch,
    db: Session = Depends(get_db),
    _auth: None = Depends(require_auth),
):
    entry = db.get(Entry, entry_id)
    if entry is None:
        raise HTTPException(status_code=404, detail="entry not found")
    entry.pinned = payload.pinned
    db.commit()
    db.refresh(entry)
    logger.info("entry pin updated entry_id=%s pinned=%s", entry_id, payload.pinned)
    return entry


@app.delete("/v1/entries/{entry_id}", status_code=204)
def delete_entry(
    entry_id: str,
    db: Session = Depends(get_db),
    _auth: None = Depends(require_auth),
):
    entry = db.get(Entry, entry_id)
    if entry is None:
        raise HTTPException(status_code=404, detail="entry not found")
    db.delete(entry)
    db.commit()
    logger.info("entry deleted entry_id=%s", entry_id)
    return Response(status_code=204)
