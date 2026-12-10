"""Configuration from environment variables. No secrets are committed.

Required:
    CLIPBOARD_API_TOKEN: static bearer token shared by all clients.
        Must be exactly 64 hexadecimal characters (256 bits), e.g. the
        output of `openssl rand -hex 32` run on the NAS. The app refuses
        to start without a valid token; short, non-hex, or placeholder
        values are rejected. Tests use a clearly fake but format-valid
        token ("ab" * 32) — never a real secret.

Optional:
    DATABASE_URL: SQLite URL only. Default sqlite:////data/clipboard.db
        (the Docker volume path). Locally, set sqlite:///./clipboard.db
    MAX_ENTRIES: retention limit, default 100 (allowed 1..100000)
    MAX_CONTENT_BYTES: max entry size in UTF-8 bytes, default 102400
        (allowed 1024..10485760)
    ENABLE_API_DOCS: "1"/"true" enables /docs, /redoc, /openapi.json
        for local development only. Default off (docs disabled).

Settings are read once at import time: changing any of them requires
a container restart.
"""

import os
import re

_TOKEN_RE = re.compile(r"^[0-9a-fA-F]{64}$")


def _int_env(name: str, default: int, minimum: int, maximum: int) -> int:
    raw = os.environ.get(name)
    if raw is None or raw == "":
        return default
    try:
        value = int(raw)
    except ValueError as exc:
        raise RuntimeError(f"{name} must be an integer, got {raw!r}") from exc
    if not minimum <= value <= maximum:
        raise RuntimeError(
            f"{name} must be between {minimum} and {maximum}, got {value}"
        )
    return value


def _validate_token(token: str) -> str:
    if not token:
        raise RuntimeError(
            "CLIPBOARD_API_TOKEN is not set. "
            "Generate one on the NAS with 'openssl rand -hex 32' and set it "
            "in .env (see .env.example). The server will not start without "
            "a token."
        )
    if "CHANGE_ME" in token or not _TOKEN_RE.match(token):
        raise RuntimeError(
            "CLIPBOARD_API_TOKEN must be exactly 64 hexadecimal characters "
            "(256 bits), e.g. the output of 'openssl rand -hex 32'. "
            "Short, non-hex, or placeholder values are rejected. "
            "Generate a fresh token on the NAS and set it in .env."
        )
    return token


class Settings:
    def __init__(self) -> None:
        self.api_token: str = _validate_token(
            os.environ.get("CLIPBOARD_API_TOKEN", "")
        )
        self.database_url: str = os.environ.get(
            "DATABASE_URL", "sqlite:////data/clipboard.db"
        )
        if not self.database_url.startswith("sqlite://"):
            raise RuntimeError(
                f"DATABASE_URL must be a SQLite URL (sqlite:///...), "
                f"got {self.database_url!r}"
            )
        self.max_entries: int = _int_env("MAX_ENTRIES", 100, 1, 100_000)
        self.max_content_bytes: int = _int_env(
            "MAX_CONTENT_BYTES", 102_400, 1_024, 10_485_760
        )
        self.enable_api_docs: bool = os.environ.get(
            "ENABLE_API_DOCS", ""
        ).strip().lower() in ("1", "true", "yes", "on")


settings = Settings()
