"""Backup / restore tests (H5).

Exercises app.backup.backup_database() (SQLite online backup API)
and restore_database() against real file databases, plus the
`python -m app.backup` CLI.
"""

import os
import sqlite3
import subprocess
import sys
import uuid
from pathlib import Path

import pytest
from sqlalchemy import create_engine
from sqlalchemy.orm import Session

from app.backup import backup_database, restore_database
from app.database import Base
from app.models import Device, Entry
from datetime import datetime, timezone

BACKEND_DIR = Path(__file__).resolve().parent.parent


def _seed_db(path: Path, n_entries: int = 3) -> list[str]:
    engine = create_engine(f"sqlite:///{path}")
    Base.metadata.create_all(bind=engine)
    now = datetime.now(timezone.utc)
    device_id = str(uuid.uuid4())
    ids = []
    with Session(engine) as session:
        session.add(Device(id=device_id, name="MacBook", platform="macOS",
                           registered_at=now, last_seen_at=now))
        for i in range(n_entries):
            entry_id = str(uuid.uuid4())
            ids.append(entry_id)
            session.add(Entry(id=entry_id, device_id=device_id,
                              content=f"entry {i}",
                              client_created_at=now,
                              server_received_at=now))
        session.commit()
    engine.dispose()
    return ids


def _read_entry_ids(path: Path) -> list[str]:
    engine = create_engine(f"sqlite:///{path}")
    try:
        with Session(engine) as session:
            return [row[0] for row in session.query(Entry.id).all()]
    finally:
        engine.dispose()


def test_backup_and_restore_round_trip(tmp_path):
    source = tmp_path / "clipboard.db"
    ids = _seed_db(source)
    backup = tmp_path / "backup.db"
    backup_database(source, backup)
    assert backup.exists() and backup.stat().st_size > 0
    # Simulate losing the live DB, then restore into a fresh location.
    restored = tmp_path / "restored.db"
    restore_database(backup, restored)
    assert sorted(_read_entry_ids(restored)) == sorted(ids)


def test_backup_captures_wal_content(tmp_path):
    # A WAL-mode DB with un-checkpointed writes: the backup must still
    # contain them (copying only the .db file would lose them).
    source = tmp_path / "clipboard.db"
    engine = create_engine(
        f"sqlite:///{source}",
        connect_args={"check_same_thread": False},
    )
    with engine.connect() as conn:
        conn.exec_driver_sql("PRAGMA journal_mode=WAL")
        conn.commit()
    Base.metadata.create_all(bind=engine)
    now = datetime.now(timezone.utc)
    device_id = str(uuid.uuid4())
    with Session(engine) as session:
        session.add(Device(id=device_id, name="MacBook", platform="macOS",
                           registered_at=now, last_seen_at=now))
        session.add(Entry(id=str(uuid.uuid4()), device_id=device_id,
                          content="in the wal", client_created_at=now,
                          server_received_at=now))
        session.commit()
    # Keep the engine open: closing the last connection checkpoints
    # the WAL away, so the -wal file only exists while it is live —
    # exactly the state a running server is in. The backup must
    # capture the entry from the live (WAL) database.
    assert (tmp_path / "clipboard.db-wal").exists()
    backup = tmp_path / "backup.db"
    backup_database(source, backup)
    assert len(_read_entry_ids(backup)) == 1
    engine.dispose()


def test_restore_removes_stale_wal_and_shm(tmp_path):
    source = tmp_path / "clipboard.db"
    ids = _seed_db(source)
    backup = tmp_path / "backup.db"
    backup_database(source, backup)
    dest = tmp_path / "live.db"
    dest.write_bytes(b"stale garbage")
    (tmp_path / "live.db-wal").write_bytes(b"stale wal")
    (tmp_path / "live.db-shm").write_bytes(b"stale shm")
    restore_database(backup, dest)
    assert not (tmp_path / "live.db-wal").exists()
    assert not (tmp_path / "live.db-shm").exists()
    assert sorted(_read_entry_ids(dest)) == sorted(ids)


def test_restore_rejects_corrupt_backup(tmp_path):
    bad = tmp_path / "bad.db"
    bad.write_bytes(b"this is not a sqlite database")
    with pytest.raises(ValueError, match="integrity check"):
        restore_database(bad, tmp_path / "live.db")


def test_backup_missing_source_raises(tmp_path):
    with pytest.raises(FileNotFoundError):
        backup_database(tmp_path / "nope.db", tmp_path / "out.db")


def test_backup_cli(tmp_path):
    source = tmp_path / "clipboard.db"
    _seed_db(source, n_entries=2)
    dest = tmp_path / "cli-backup.db"
    env = {"PATH": os.environ["PATH"], "PYTHONPATH": str(BACKEND_DIR)}
    proc = subprocess.run(
        [sys.executable, "-m", "app.backup", "backup",
         str(source), str(dest)],
        env=env, capture_output=True, text=True, timeout=60,
    )
    assert proc.returncode == 0, proc.stderr
    assert len(_read_entry_ids(dest)) == 2
    # The backup file itself is a valid SQLite DB.
    conn = sqlite3.connect(dest)
    assert conn.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
    conn.close()
