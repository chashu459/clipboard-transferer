"""Test setup: env must be set BEFORE the app is imported, because
config.py refuses to start without CLIPBOARD_API_TOKEN and database.py
builds its engine from DATABASE_URL at import time."""

import os
import sys
from pathlib import Path

os.environ["CLIPBOARD_API_TOKEN"] = "ab" * 32  # fake, format-valid test token
os.environ["DATABASE_URL"] = "sqlite://"

BACKEND_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(BACKEND_DIR))

import pytest  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from app.database import SessionLocal, init_db  # noqa: E402
from app.main import app  # noqa: E402
from app.models import Device, Entry  # noqa: E402


@pytest.fixture()
def client():
    with TestClient(app) as c:
        yield c


@pytest.fixture(autouse=True)
def _clean_db():
    """Wipe tables before and after each test (shared in-memory DB).
    Runs before the TestClient lifespan, so create the tables first."""
    init_db()
    db = SessionLocal()
    db.query(Entry).delete()
    db.query(Device).delete()
    db.commit()
    db.close()
    yield
    db = SessionLocal()
    db.query(Entry).delete()
    db.query(Device).delete()
    db.commit()
    db.close()


@pytest.fixture()
def auth_headers():
    return {"Authorization": "Bearer " + "ab" * 32}
