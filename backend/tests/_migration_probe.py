"""Probe script for migration tests (run as a subprocess with
CLIPBOARD_API_TOKEN and DATABASE_URL set in the environment).

Usage: python _migration_probe.py <empty|legacy> <db-path>
Prints a JSON result to stdout:
  {"tables": [...], "version": "<head revision>"|null,
   "entry_ids": [...], "columns": {"devices": [...], "entries": [...]},
   "indexes": [...]}
"""

import json
import sys
from datetime import datetime, timezone
from pathlib import Path

import uuid

MODE = sys.argv[1]
DB_PATH = Path(sys.argv[2])

# Legacy mode: build the old M1 database first, exactly as the
# pre-Alembic code did (no alembic_version row), with data. The DDL
# is spelled out rather than using current model metadata, so later
# columns (e.g. entries.pinned) are absent just as they were then.
if MODE == "legacy":
    from app.database import engine
    from sqlalchemy import text

    now = datetime.now(timezone.utc)
    device_id = str(uuid.uuid4())
    entry_id = str(uuid.uuid4())
    with engine.begin() as conn:
        conn.execute(text(
            "CREATE TABLE devices ("
            "id VARCHAR(36) NOT NULL PRIMARY KEY, "
            "name VARCHAR(200) NOT NULL, platform VARCHAR(100), "
            "registered_at DATETIME NOT NULL, "
            "last_seen_at DATETIME NOT NULL)"
        ))
        conn.execute(text(
            "CREATE TABLE entries ("
            "id VARCHAR(36) NOT NULL PRIMARY KEY, "
            "device_id VARCHAR(36) NOT NULL REFERENCES devices(id), "
            "content TEXT NOT NULL, "
            "client_created_at DATETIME NOT NULL, "
            "server_received_at DATETIME NOT NULL)"
        ))
        conn.execute(text(
            "CREATE INDEX ix_entries_server_received_at "
            "ON entries (server_received_at)"
        ))
        conn.execute(
            text("INSERT INTO devices VALUES (:id, :name, :platform, "
                 ":registered_at, :last_seen_at)"),
            {"id": device_id, "name": "Legacy Mac", "platform": "macOS",
             "registered_at": now, "last_seen_at": now},
        )
        conn.execute(
            text("INSERT INTO entries VALUES (:id, :device_id, :content, "
                 ":client_created_at, :server_received_at)"),
            {"id": entry_id, "device_id": device_id,
             "content": "legacy entry", "client_created_at": now,
             "server_received_at": now},
        )
    engine.dispose()

# Now run the current startup migration path.
from app.database import init_db, engine  # noqa: E402
from sqlalchemy import inspect, text  # noqa: E402
from sqlalchemy.orm import Session  # noqa: E402
from app.models import Entry  # noqa: E402

init_db()
# A second init_db() must be a harmless no-op (idempotent startup).
init_db()

inspector = inspect(engine)
tables = sorted(inspector.get_table_names())
version = None
if "alembic_version" in tables:
    with engine.connect() as conn:
        row = conn.execute(
            text("SELECT version_num FROM alembic_version")
        ).fetchone()
        version = row[0] if row else None
with Session(engine) as session:
    entry_ids = sorted(row[0] for row in session.query(Entry.id).all())

print(json.dumps({
    "tables": tables,
    "version": version,
    "entry_ids": entry_ids,
    "columns": {
        t: [c["name"] for c in inspector.get_columns(t)]
        for t in ("devices", "entries")
    },
    "indexes": [
        i["name"] for i in inspector.get_indexes("entries")
    ],
}))
