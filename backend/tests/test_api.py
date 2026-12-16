"""M1 API tests. Plain-text clipboard content is used in test fixtures
only; the server never logs it (see test_no_content_in_logs)."""

import os
import subprocess
import sys
import uuid
from datetime import datetime, timezone
from pathlib import Path

from app.config import settings

DEVICE_ID = str(uuid.uuid4())
OTHER_DEVICE_ID = str(uuid.uuid4())
NOW = datetime.now(timezone.utc).isoformat()


def _device_payload(device_id=DEVICE_ID, name="MacBook", platform="macOS"):
    return {"id": device_id, "name": name, "platform": platform}


def _entry_payload(entry_id=None, device_id=DEVICE_ID, content="hello",
                   created_at=NOW):
    return {
        "id": entry_id or str(uuid.uuid4()),
        "device_id": device_id,
        "content": content,
        "client_created_at": created_at,
    }


def _register(client, headers, device_id=DEVICE_ID):
    r = client.post("/v1/devices", json=_device_payload(device_id), headers=headers)
    assert r.status_code in (200, 201), r.text
    return r.json()


# --- Health / auth --------------------------------------------------------

def test_health_unauthenticated(client):
    r = client.get("/health")
    assert r.status_code == 200
    assert r.json() == {"status": "ok"}


def test_protected_endpoints_require_auth(client):
    for method, path in [
        ("get", "/v1/devices"),
        ("post", "/v1/devices"),
        ("get", "/v1/entries"),
        ("post", "/v1/entries"),
        ("get", f"/v1/entries/{uuid.uuid4()}"),
        ("delete", f"/v1/entries/{uuid.uuid4()}"),
        ("patch", f"/v1/entries/{uuid.uuid4()}"),
        ("delete", "/v1/entries"),
    ]:
        r = client.request(method, path, json={} if method in ("post", "patch") else None)
        assert r.status_code == 401, (method, path, r.status_code)
        assert "detail" in r.json()


def test_wrong_token_is_401(client):
    r = client.get("/v1/entries", headers={"Authorization": "Bearer nope"})
    assert r.status_code == 401


def test_startup_fails_without_token():
    backend_dir = Path(__file__).resolve().parent.parent
    env = {"PATH": os.environ["PATH"], "PYTHONPATH": str(backend_dir)}
    proc = subprocess.run(
        [sys.executable, "-c", "import app.main"],
        env=env, capture_output=True, text=True, timeout=60,
    )
    assert proc.returncode != 0
    assert "CLIPBOARD_API_TOKEN" in proc.stderr


# --- Devices --------------------------------------------------------------

def test_device_register_and_reregister(client, auth_headers):
    first = _register(client, auth_headers)
    assert first["id"] == DEVICE_ID
    assert first["name"] == "MacBook"
    assert first["registered_at"] == first["last_seen_at"]

    again = client.post(
        "/v1/devices",
        json=_device_payload(name="MacBook Pro", platform="macOS"),
        headers=auth_headers,
    )
    assert again.status_code == 200
    assert again.json()["id"] == DEVICE_ID
    assert again.json()["name"] == "MacBook Pro"
    # Re-registering keeps the original registration time.
    assert again.json()["registered_at"] == first["registered_at"]

    listed = client.get("/v1/devices", headers=auth_headers)
    assert listed.status_code == 200
    assert [d["id"] for d in listed.json()] == [DEVICE_ID]


def test_device_validation(client, auth_headers):
    r = client.post("/v1/devices", json={"id": "not-a-uuid", "name": "x"},
                    headers=auth_headers)
    assert r.status_code == 422
    r = client.post("/v1/devices", json={"id": str(uuid.uuid4()), "name": ""},
                    headers=auth_headers)
    assert r.status_code == 422


# --- Entries ---------------------------------------------------------------

def test_create_and_get_entry(client, auth_headers):
    _register(client, auth_headers)
    payload = _entry_payload(content="copied text")
    r = client.post("/v1/entries", json=payload, headers=auth_headers)
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["id"] == payload["id"]
    assert body["device_id"] == DEVICE_ID
    assert body["content"] == "copied text"
    assert body["client_created_at"].startswith(NOW[:19])
    assert body["server_received_at"]
    assert body["pinned"] is False

    got = client.get(f"/v1/entries/{payload['id']}", headers=auth_headers)
    assert got.status_code == 200
    assert got.json()["content"] == "copied text"


def test_unknown_device_rejected(client, auth_headers):
    r = client.post("/v1/entries", json=_entry_payload(), headers=auth_headers)
    assert r.status_code == 400
    assert "unknown device" in r.json()["detail"]


def test_idempotent_reupload(client, auth_headers):
    _register(client, auth_headers)
    payload = _entry_payload(content="once only")
    first = client.post("/v1/entries", json=payload, headers=auth_headers)
    assert first.status_code == 201
    second = client.post("/v1/entries", json=payload, headers=auth_headers)
    assert second.status_code == 200
    assert second.json() == first.json()
    listed = client.get("/v1/entries", headers=auth_headers)
    assert len(listed.json()) == 1


def test_consecutive_identical_content_deduplicated(client, auth_headers):
    _register(client, auth_headers)
    codes = []
    for _ in range(3):
        r = client.post("/v1/entries", json=_entry_payload(content="same"),
                        headers=auth_headers)
        codes.append(r.status_code)
    assert codes == [201, 200, 200]
    listed = client.get("/v1/entries", headers=auth_headers)
    assert len(listed.json()) == 1


def test_list_newest_first_and_pagination(client, auth_headers):
    _register(client, auth_headers)
    ids = []
    for i in range(5):
        payload = _entry_payload(content=f"entry {i}")
        r = client.post("/v1/entries", json=payload, headers=auth_headers)
        assert r.status_code == 201
        ids.append(payload["id"])
    # Newest first = reverse creation order.
    listed = client.get("/v1/entries", headers=auth_headers).json()
    assert [e["id"] for e in listed] == list(reversed(ids))

    page1 = client.get("/v1/entries?limit=2&offset=0",
                       headers=auth_headers).json()
    page2 = client.get("/v1/entries?limit=2&offset=2",
                       headers=auth_headers).json()
    assert [e["id"] for e in page1] == list(reversed(ids))[:2]
    assert [e["id"] for e in page2] == list(reversed(ids))[2:4]
    assert len({e["id"] for e in page1 + page2}) == 4

    # Limit is capped at 100.
    r = client.get("/v1/entries?limit=101", headers=auth_headers)
    assert r.status_code == 422
    r = client.get("/v1/entries?limit=0", headers=auth_headers)
    assert r.status_code == 422


def test_retention_pruning(client, auth_headers, monkeypatch):
    monkeypatch.setattr(settings, "max_entries", 3)
    _register(client, auth_headers)
    ids = []
    for i in range(5):
        payload = _entry_payload(content=f"entry {i}")
        client.post("/v1/entries", json=payload, headers=auth_headers)
        ids.append(payload["id"])
    listed = client.get("/v1/entries", headers=auth_headers).json()
    assert len(listed) == 3
    # Oldest two pruned; newest three kept, newest first.
    assert [e["id"] for e in listed] == list(reversed(ids[2:]))


def test_oversize_content_rejected(client, auth_headers, monkeypatch):
    monkeypatch.setattr(settings, "max_content_bytes", 10)
    _register(client, auth_headers)
    r = client.post("/v1/entries",
                    json=_entry_payload(content="this is too long"),
                    headers=auth_headers)
    assert r.status_code == 413


def test_get_and_delete_404s(client, auth_headers):
    missing = str(uuid.uuid4())
    assert client.get(f"/v1/entries/{missing}", headers=auth_headers).status_code == 404
    assert client.delete(f"/v1/entries/{missing}", headers=auth_headers).status_code == 404


def test_delete_entry(client, auth_headers):
    _register(client, auth_headers)
    payload = _entry_payload(content="to delete")
    client.post("/v1/entries", json=payload, headers=auth_headers)
    r = client.delete(f"/v1/entries/{payload['id']}", headers=auth_headers)
    assert r.status_code == 204
    assert client.get(f"/v1/entries/{payload['id']}",
                      headers=auth_headers).status_code == 404
    assert client.get("/v1/entries", headers=auth_headers).json() == []


def test_upload_updates_device_last_seen(client, auth_headers):
    first = _register(client, auth_headers)
    payload = _entry_payload(content="ping")
    client.post("/v1/entries", json=payload, headers=auth_headers)
    listed = client.get("/v1/devices", headers=auth_headers).json()
    assert listed[0]["last_seen_at"] >= first["last_seen_at"]


def test_pin_sorts_first_and_unpin_restores_order(client, auth_headers):
    _register(client, auth_headers)
    ids = []
    for i in range(3):
        payload = _entry_payload(content=f"entry {i}")
        assert client.post("/v1/entries", json=payload,
                           headers=auth_headers).status_code == 201
        ids.append(payload["id"])
    # Pin the oldest: it jumps above newer unpinned entries.
    r = client.patch(f"/v1/entries/{ids[0]}", json={"pinned": True},
                     headers=auth_headers)
    assert r.status_code == 200, r.text
    assert r.json()["pinned"] is True
    listed = client.get("/v1/entries", headers=auth_headers).json()
    assert [e["id"] for e in listed] == [ids[0], ids[2], ids[1]]
    # Unpin: back to newest-first.
    r = client.patch(f"/v1/entries/{ids[0]}", json={"pinned": False},
                     headers=auth_headers)
    assert r.status_code == 200
    assert r.json()["pinned"] is False
    listed = client.get("/v1/entries", headers=auth_headers).json()
    assert [e["id"] for e in listed] == list(reversed(ids))


def test_patch_entry_404(client, auth_headers):
    r = client.patch(f"/v1/entries/{uuid.uuid4()}", json={"pinned": True},
                     headers=auth_headers)
    assert r.status_code == 404


def test_pinned_entries_exempt_from_retention(client, auth_headers, monkeypatch):
    monkeypatch.setattr(settings, "max_entries", 3)
    _register(client, auth_headers)
    pinned_payload = _entry_payload(content="keep me")
    client.post("/v1/entries", json=pinned_payload, headers=auth_headers)
    client.patch(f"/v1/entries/{pinned_payload['id']}",
                 json={"pinned": True}, headers=auth_headers)
    ids = []
    for i in range(5):
        payload = _entry_payload(content=f"entry {i}")
        client.post("/v1/entries", json=payload, headers=auth_headers)
        ids.append(payload["id"])
    listed = client.get("/v1/entries", headers=auth_headers).json()
    # Pinned entry survives on top; newest 3 unpinned follow. Pinned
    # does not count toward the retention limit.
    assert [e["id"] for e in listed] == [pinned_payload["id"]] + list(reversed(ids[2:]))


def test_clear_entries_removes_all_including_pinned(client, auth_headers):
    _register(client, auth_headers)
    ids = []
    for i in range(3):
        payload = _entry_payload(content=f"entry {i}")
        client.post("/v1/entries", json=payload, headers=auth_headers)
        ids.append(payload["id"])
    client.patch(f"/v1/entries/{ids[0]}", json={"pinned": True},
                 headers=auth_headers)
    r = client.delete("/v1/entries", headers=auth_headers)
    assert r.status_code == 204
    assert client.get("/v1/entries", headers=auth_headers).json() == []


def test_duplicate_of_newest_returns_existing(client, auth_headers):
    _register(client, auth_headers)
    first = _entry_payload(content="same text")
    r1 = client.post("/v1/entries", json=first, headers=auth_headers)
    assert r1.status_code == 201
    again = _entry_payload(content="same text")
    r2 = client.post("/v1/entries", json=again, headers=auth_headers)
    assert r2.status_code == 200
    assert r2.json()["id"] == first["id"]
    assert len(client.get("/v1/entries", headers=auth_headers).json()) == 1


def test_repush_after_other_entry_inserts(client, auth_headers):
    _register(client, auth_headers)
    client.post("/v1/entries", json=_entry_payload(content="alpha"),
                headers=auth_headers)
    client.post("/v1/entries", json=_entry_payload(content="beta"),
                headers=auth_headers)
    r = client.post("/v1/entries", json=_entry_payload(content="alpha"),
                    headers=auth_headers)
    assert r.status_code == 201
    assert len(client.get("/v1/entries", headers=auth_headers).json()) == 3
