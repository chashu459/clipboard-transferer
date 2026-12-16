"""Migration tests (M5): init_db() must work from an empty database
and against an existing M1 database created by the old create_all()
code, without data loss. The migration runs in a subprocess (a fresh
process per case) because the engine is built from DATABASE_URL at
import time.
"""

import json
import os
import subprocess
import sys
from pathlib import Path

BACKEND_DIR = Path(__file__).resolve().parent.parent
VALID_TOKEN = "ab" * 32
EXPECTED_COLUMNS = {
    "devices": ["id", "name", "platform", "registered_at", "last_seen_at"],
    "entries": ["id", "device_id", "content", "client_created_at",
                "server_received_at", "pinned"],
}


def _probe(mode: str, db_path: Path) -> dict:
    env = {
        "PATH": os.environ["PATH"],
        "PYTHONPATH": str(BACKEND_DIR),
        "CLIPBOARD_API_TOKEN": VALID_TOKEN,
        "DATABASE_URL": f"sqlite:///{db_path}",
    }
    proc = subprocess.run(
        [sys.executable, str(Path(__file__).parent / "_migration_probe.py"),
         mode, str(db_path)],
        env=env, capture_output=True, text=True, timeout=120,
    )
    assert proc.returncode == 0, proc.stderr
    return json.loads(proc.stdout.strip().splitlines()[-1])


def test_migration_from_empty_database(tmp_path):
    result = _probe("empty", tmp_path / "empty.db")
    assert result["version"] == "0002_entry_pinned"
    assert "devices" in result["tables"]
    assert "entries" in result["tables"]
    assert "alembic_version" in result["tables"]
    assert result["columns"] == EXPECTED_COLUMNS
    assert "ix_entries_server_received_at" in result["indexes"]
    assert result["entry_ids"] == []


def test_migration_from_legacy_m1_database(tmp_path):
    db_path = tmp_path / "legacy.db"
    result = _probe("legacy", db_path)
    assert result["version"] == "0002_entry_pinned"
    assert result["columns"] == EXPECTED_COLUMNS
    # The pre-existing entry survives the stamp, and the second
    # init_db() inside the probe did not drop or duplicate anything.
    assert len(result["entry_ids"]) == 1
