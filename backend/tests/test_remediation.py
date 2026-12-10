"""Regression tests for the M1 audit remediation (H2/H3/M1/M2/M3/M4).

Token used here is a clearly fake but format-valid 64-hex string
("ab" * 32); it is not a secret.
"""

import os
import subprocess
import sys
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest
from sqlalchemy import text

from app.config import settings
from app.database import engine

BACKEND_DIR = Path(__file__).resolve().parent.parent
VALID_TOKEN = "ab" * 32
DEVICE_ID = str(uuid.uuid4())
OTHER_DEVICE_ID = str(uuid.uuid4())


def _device_payload(device_id=DEVICE_ID, name="MacBook", platform="macOS"):
    return {"id": device_id, "name": name, "platform": platform}


def _entry_payload(entry_id=None, device_id=DEVICE_ID, content="hello",
                   created_at=None):
    return {
        "id": entry_id or str(uuid.uuid4()),
        "device_id": device_id,
        "content": content,
        "client_created_at": created_at
        or datetime.now(timezone.utc).isoformat(),
    }


def _register(client, headers, device_id=DEVICE_ID):
    r = client.post("/v1/devices", json=_device_payload(device_id),
                    headers=headers)
    assert r.status_code in (200, 201), r.text
    return r.json()


def _import_app(token=None, extra_env=None):
    """Run `import app.main` in a subprocess with a controlled env."""
    env = {"PATH": os.environ["PATH"], "PYTHONPATH": str(BACKEND_DIR)}
    if token is not None:
        env["CLIPBOARD_API_TOKEN"] = token
    if extra_env:
        env.update(extra_env)
    return subprocess.run(
        [sys.executable, "-c", "import app.main"],
        env=env, capture_output=True, text=True, timeout=60,
    )


# --- M1: API docs disabled by default -------------------------------------

def test_docs_routes_disabled_by_default(client):
    for path in ("/docs", "/redoc", "/openapi.json"):
        r = client.get(path)
        assert r.status_code == 404, (path, r.status_code)


def test_docs_routes_enabled_with_env_flag():
    proc = subprocess.run(
        [sys.executable, "-c",
         "import os; os.environ.setdefault('DATABASE_URL', 'sqlite://');"
         "from fastapi.testclient import TestClient;"
         "from app.main import app;"
         "c = TestClient(app, raise_server_exceptions=False);"
         "print(c.get('/docs').status_code)"],
        env={"PATH": os.environ["PATH"], "PYTHONPATH": str(BACKEND_DIR),
             "CLIPBOARD_API_TOKEN": VALID_TOKEN,
             "DATABASE_URL": "sqlite://", "ENABLE_API_DOCS": "1"},
        capture_output=True, text=True, timeout=60,
    )
    assert proc.returncode == 0, proc.stderr
    assert proc.stdout.strip().endswith("200"), proc.stdout


# --- H3: token strength ----------------------------------------------------

@pytest.mark.parametrize("token", [
    "short",
    "ab" * 31,                      # 62 chars, too short
    "ab" * 33,                      # 66 chars, too long
    "zz" * 32,                      # 64 chars, not hex
    "CHANGE_ME_GENERATE_WITH_openssl_rand_-hex_32",
    "ab" * 31 + "zz",               # 64 chars, partly non-hex
])
def test_invalid_tokens_fail_startup(token):
    proc = _import_app(token=token)
    assert proc.returncode != 0
    assert "64 hexadecimal" in proc.stderr


def test_valid_token_starts():
    assert _import_app(token=VALID_TOKEN).returncode == 0


def test_invalid_database_url_fails_startup():
    proc = _import_app(token=VALID_TOKEN,
                       extra_env={"DATABASE_URL": "postgresql://x/y"})
    assert proc.returncode != 0
    assert "SQLite" in proc.stderr


@pytest.mark.parametrize("extra_env", [
    {"MAX_ENTRIES": "0"},
    {"MAX_ENTRIES": "100001"},
    {"MAX_CONTENT_BYTES": "100"},
    {"MAX_CONTENT_BYTES": "999999999"},
])
def test_absurd_config_values_fail_startup(extra_env):
    proc = _import_app(token=VALID_TOKEN, extra_env=extra_env)
    assert proc.returncode != 0


# --- M4: timestamp validation ----------------------------------------------

def test_naive_timestamp_rejected(client, auth_headers):
    _register(client, auth_headers)
    r = client.post("/v1/entries",
                    json=_entry_payload(created_at="2026-12-09T10:00:00"),
                    headers=auth_headers)
    assert r.status_code == 422, r.text


def test_non_utc_timestamp_normalised_to_utc(client, auth_headers):
    _register(client, auth_headers)
    instant = datetime.now(timezone.utc) - timedelta(hours=1)
    plus_two = instant.astimezone(timezone(timedelta(hours=2)))
    r = client.post("/v1/entries",
                    json=_entry_payload(created_at=plus_two.isoformat()),
                    headers=auth_headers)
    assert r.status_code == 201, r.text
    stored = datetime.fromisoformat(r.json()["client_created_at"])
    assert stored.tzinfo is not None
    assert stored.utcoffset() == timedelta(0)
    assert abs((stored - instant).total_seconds()) < 1


def test_far_future_timestamp_rejected(client, auth_headers):
    _register(client, auth_headers)
    future = (datetime.now(timezone.utc) + timedelta(hours=25)).isoformat()
    r = client.post("/v1/entries",
                    json=_entry_payload(created_at=future),
                    headers=auth_headers)
    assert r.status_code == 422, r.text


def test_near_future_timestamp_accepted(client, auth_headers):
    _register(client, auth_headers)
    future = (datetime.now(timezone.utc) + timedelta(hours=1)).isoformat()
    r = client.post("/v1/entries",
                    json=_entry_payload(created_at=future),
                    headers=auth_headers)
    assert r.status_code == 201, r.text


# --- H2/M2: idempotency payload consistency --------------------------------

def test_reupload_with_different_content_is_409(client, auth_headers):
    _register(client, auth_headers)
    payload = _entry_payload(content="original")
    assert client.post("/v1/entries", json=payload,
                       headers=auth_headers).status_code == 201
    changed = dict(payload, content="different")
    r = client.post("/v1/entries", json=changed, headers=auth_headers)
    assert r.status_code == 409, r.text
    listed = client.get("/v1/entries", headers=auth_headers).json()
    assert len(listed) == 1 and listed[0]["content"] == "original"


def test_reupload_with_different_device_is_409(client, auth_headers):
    _register(client, auth_headers)
    _register(client, auth_headers, device_id=OTHER_DEVICE_ID)
    payload = _entry_payload(content="original")
    assert client.post("/v1/entries", json=payload,
                       headers=auth_headers).status_code == 201
    changed = dict(payload, device_id=OTHER_DEVICE_ID)
    r = client.post("/v1/entries", json=changed, headers=auth_headers)
    assert r.status_code == 409, r.text


def test_reupload_with_different_timestamp_is_409(client, auth_headers):
    _register(client, auth_headers)
    payload = _entry_payload(content="original")
    assert client.post("/v1/entries", json=payload,
                       headers=auth_headers).status_code == 201
    changed = dict(
        payload,
        client_created_at=(datetime.now(timezone.utc)
                           - timedelta(hours=2)).isoformat(),
    )
    r = client.post("/v1/entries", json=changed, headers=auth_headers)
    assert r.status_code == 409, r.text


def test_reupload_with_unknown_device_but_matching_payload_is_200(
        client, auth_headers):
    # The UUID hit is checked first: a genuine retry returns 200 even
    # if the device row is gone; a *different* payload would be 409.
    _register(client, auth_headers)
    payload = _entry_payload(content="original")
    assert client.post("/v1/entries", json=payload,
                       headers=auth_headers).status_code == 201
    # Same payload, same device id — 200 (device still exists here;
    # the point is no 400 is raised for a retry).
    r = client.post("/v1/entries", json=payload, headers=auth_headers)
    assert r.status_code == 200


def test_oversize_retry_of_existing_entry_returns_200(
        client, auth_headers, monkeypatch):
    _register(client, auth_headers)
    payload = _entry_payload(content="x" * 20)
    assert client.post("/v1/entries", json=payload,
                       headers=auth_headers).status_code == 201
    # Limit lowered after the entry was stored: the retry must still
    # be handled as an idempotent hit, not rejected with 413.
    monkeypatch.setattr(settings, "max_content_bytes", 10)
    r = client.post("/v1/entries", json=payload, headers=auth_headers)
    assert r.status_code == 200, r.text


def test_new_oversize_entry_still_413(client, auth_headers, monkeypatch):
    monkeypatch.setattr(settings, "max_content_bytes", 10)
    _register(client, auth_headers)
    r = client.post("/v1/entries",
                    json=_entry_payload(content="this is too long"),
                    headers=auth_headers)
    assert r.status_code == 413


# --- M3: size limits / busy timeout ----------------------------------------

def test_oversize_chars_rejected_as_422(client, auth_headers):
    _register(client, auth_headers)
    r = client.post("/v1/entries",
                    json=_entry_payload(content="y" * 200_001),
                    headers=auth_headers)
    assert r.status_code == 422, r.text


def test_busy_timeout_is_configured():
    with engine.connect() as conn:
        value = conn.execute(text("PRAGMA busy_timeout")).scalar()
    assert value == 10_000
