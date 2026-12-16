"""Pydantic schemas for the API. All timestamps are UTC ISO-8601.

Client timestamps must be timezone-aware (e.g. "...Z" or "+00:00");
naive datetimes are rejected with a 422. Aware timestamps are
normalised to UTC on input. Timestamps more than 24 hours in the
future are rejected — a client clock that far off is misconfigured,
and far-future copy times would confuse history display.
"""

import uuid
from datetime import datetime, timedelta, timezone

from pydantic import BaseModel, Field, field_validator

MAX_FUTURE_SKEW = timedelta(hours=24)

# First line of defence on entry size (characters). The authoritative
# limit is the UTF-8 byte check in main.py (MAX_CONTENT_BYTES);
# 200_000 chars is comfortably above any legitimate entry while
# bounding how much a single request body can be before the byte
# check runs.
MAX_CONTENT_CHARS = 200_000


class DeviceCreate(BaseModel):
    id: uuid.UUID
    name: str = Field(min_length=1, max_length=200)
    platform: str | None = Field(default=None, max_length=100)


class DeviceOut(BaseModel):
    id: uuid.UUID
    name: str
    platform: str | None
    registered_at: datetime
    last_seen_at: datetime

    model_config = {"from_attributes": True}

    @field_validator("registered_at", "last_seen_at", mode="before")
    @classmethod
    def _ensure_utc(cls, value):
        return _ensure_utc(value)


class EntryCreate(BaseModel):
    id: uuid.UUID
    device_id: uuid.UUID
    content: str = Field(min_length=1, max_length=MAX_CONTENT_CHARS)
    client_created_at: datetime

    @field_validator("client_created_at")
    @classmethod
    def _validate_client_timestamp(cls, value: datetime) -> datetime:
        if value.tzinfo is None:
            raise ValueError(
                "client_created_at must include a timezone offset, "
                "e.g. '2026-12-09T10:00:00Z' (UTC)"
            )
        value = value.astimezone(timezone.utc)
        if value > datetime.now(timezone.utc) + MAX_FUTURE_SKEW:
            raise ValueError(
                "client_created_at is more than 24 hours in the future; "
                "check the client clock"
            )
        return value


class EntryOut(BaseModel):
    id: uuid.UUID
    device_id: uuid.UUID
    content: str
    client_created_at: datetime
    server_received_at: datetime
    pinned: bool = False

    model_config = {"from_attributes": True}

    @field_validator("client_created_at", "server_received_at", mode="before")
    @classmethod
    def _ensure_utc(cls, value):
        return _ensure_utc(value)


class EntryPatch(BaseModel):
    pinned: bool


def _ensure_utc(value):
    """Attach UTC to a naive datetime read back from SQLite (SQLite
    returns naive datetimes for DateTime(timezone=True) columns even
    though values were written as UTC); pass aware values through
    normalised to UTC."""
    if isinstance(value, datetime):
        if value.tzinfo is None:
            return value.replace(tzinfo=timezone.utc)
        return value.astimezone(timezone.utc)
    return value
