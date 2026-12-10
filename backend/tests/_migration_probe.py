"""Probe script for migration tests (run as a subprocess with
CLIPBOARD_API_TOKEN and DATABASE_URL set in the environment).

Usage: python _migration_probe.py <empty|legacy> <db-path>
Prints a JSON result to stdout:
  {"tables": [...], "version": "0001_initial"|null,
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
# pre-Alembic code did (create_all, no alembic_version row), with data.
if MODE == "legacy":
    from app.database import Base, engine
    from app.models import Device, Entry
    from sqlalchemy.orm import Session

    Base.metadata.create_all(bind=engine)
    now = datetime.now(timezone.utc)
    device_id = str(uuid.uuid4())
    entry_id = str(uuid.uuid4())
    with Session(engine) as session:
        session.add(Device(id=device_id, name="Legacy Mac",
                           platform="macOS", registered_at=now,
                           last_seen_at=now))
        session.add(Entry(id=entry_id, device_id=device_id,
                          content="legacy entry", client_created_at=now,
                          server_received_at=now))
        session.commit()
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
