"""Concurrency tests (H2/M7) against a real uvicorn server backed by
a file SQLite database — the closest local equivalent of the NAS
deployment. Each test starts its own server subprocess (ephemeral,
terminated in teardown) on a free localhost port.
"""

import os
import socket
import subprocess
import sys
import threading
import time
import uuid
from datetime import datetime, timezone
from pathlib import Path

import httpx

BACKEND_DIR = Path(__file__).resolve().parent.parent
VALID_TOKEN = "ab" * 32


def _free_port() -> int:
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


class _Server:
    def __init__(self, tmp_path, max_entries):
        self.db_path = tmp_path / "server.db"
        self.port = _free_port()
        self.base_url = f"http://127.0.0.1:{self.port}"
        self.headers = {"Authorization": f"Bearer {VALID_TOKEN}"}
        env = {
            "PATH": os.environ["PATH"],
            "PYTHONPATH": str(BACKEND_DIR),
            "CLIPBOARD_API_TOKEN": VALID_TOKEN,
            "DATABASE_URL": f"sqlite:///{self.db_path}",
            "MAX_ENTRIES": str(max_entries),
        }
        log = open(tmp_path / "uvicorn.log", "wb")
        self.proc = subprocess.Popen(
            [sys.executable, "-m", "uvicorn", "app.main:app",
             "--host", "127.0.0.1", "--port", str(self.port)],
            cwd=str(BACKEND_DIR), env=env,
            stdout=log, stderr=subprocess.STDOUT,
        )
        self._log = log
        deadline = time.time() + 20
        try:
            while time.time() < deadline:
                try:
                    # trust_env=False: the dev VM sets proxy env vars that
                    # httpx would otherwise try to route localhost through.
                    with httpx.Client(trust_env=False, timeout=1) as client:
                        r = client.get(f"{self.base_url}/health")
                    if r.status_code == 200:
                        return
                except httpx.HTTPError:
                    pass
                if self.proc.poll() is not None:
                    raise RuntimeError(
                        f"server exited early: {(tmp_path / 'uvicorn.log').read_text()}"
                    )
                time.sleep(0.2)
        except Exception:
            # Never leave an orphaned server behind if startup fails.
            self.stop()
            raise
        # Timed out without becoming healthy: stop the server, then fail.
        self.stop()
        raise RuntimeError("server did not become healthy in time")

    def stop(self):
        self.proc.terminate()
        try:
            self.proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait(timeout=5)
        self._log.close()

    def register(self, device_id):
        with httpx.Client(trust_env=False, timeout=10) as client:
            r = client.post(
                f"{self.base_url}/v1/devices",
                json={"id": device_id, "name": "Test Mac",
                      "platform": "macOS"},
                headers=self.headers,
            )
        assert r.status_code in (200, 201), r.text

    def list_entries(self):
        with httpx.Client(trust_env=False, timeout=10) as client:
            return client.get(f"{self.base_url}/v1/entries?limit=100",
                              headers=self.headers).json()


def _post_entry(server, payload, results, index):
    try:
        with httpx.Client(trust_env=False, timeout=15) as client:
            r = client.post(f"{server.base_url}/v1/entries", json=payload,
                            headers=server.headers)
            results[index] = r.status_code
    except Exception as exc:  # noqa: BLE001 — record thread failures
        results[index] = f"error: {exc!r}"


def _run_threads(server, payloads):
    results = [None] * len(payloads)
    threads = [
        threading.Thread(target=_post_entry, args=(server, p, results, i))
        for i, p in enumerate(payloads)
    ]
    for t in threads:
        t.start()
    for t in threads:
        t.join(timeout=30)
    return results


def test_concurrent_same_uuid_no_500s(tmp_path):
    server = _Server(tmp_path, max_entries=100)
    try:
        device_id = str(uuid.uuid4())
        server.register(device_id)
        entry_id = str(uuid.uuid4())
        payload = {
            "id": entry_id,
            "device_id": device_id,
            "content": "same copy event",
            "client_created_at": datetime.now(timezone.utc).isoformat(),
        }
        statuses = _run_threads(server, [dict(payload) for _ in range(8)])
        assert all(isinstance(s, int) for s in statuses), statuses
        assert not any(s >= 500 for s in statuses), statuses
        assert sorted(statuses).count(201) == 1, statuses
        assert sorted(statuses).count(200) == 7, statuses
        listed = server.list_entries()
        assert len(listed) == 1
        assert listed[0]["id"] == entry_id
    finally:
        server.stop()


def test_concurrent_same_uuid_with_mismatch_is_409_not_500(tmp_path):
    server = _Server(tmp_path, max_entries=100)
    try:
        device_id = str(uuid.uuid4())
        server.register(device_id)
        entry_id = str(uuid.uuid4())
        base = {
            "id": entry_id,
            "device_id": device_id,
            "content": "original",
            "client_created_at": datetime.now(timezone.utc).isoformat(),
        }
        payloads = [dict(base)] * 4 + [
            dict(base, content="different") for _ in range(4)
        ]
        statuses = _run_threads(server, payloads)
        assert all(isinstance(s, int) for s in statuses), statuses
        assert not any(s >= 500 for s in statuses), statuses
        assert sorted(statuses).count(201) == 1, statuses
        # Genuine retries -> 200, mismatched payloads -> 409.
        assert sorted(statuses).count(200) == 3, statuses
        assert sorted(statuses).count(409) == 4, statuses
        listed = server.list_entries()
        assert len(listed) == 1
        assert listed[0]["content"] == "original"
    finally:
        server.stop()


def test_concurrent_retention_never_exceeds_limit(tmp_path):
    server = _Server(tmp_path, max_entries=5)
    try:
        device_id = str(uuid.uuid4())
        server.register(device_id)
        payloads = [{
            "id": str(uuid.uuid4()),
            "device_id": device_id,
            "content": f"entry {i}",
            "client_created_at": datetime.now(timezone.utc).isoformat(),
        } for i in range(20)]
        statuses = _run_threads(server, payloads)
        assert all(isinstance(s, int) for s in statuses), statuses
        assert not any(s >= 500 for s in statuses), statuses
        assert sorted(statuses).count(201) == 20, statuses
        listed = server.list_entries()
        assert len(listed) == 5, listed
    finally:
        server.stop()
