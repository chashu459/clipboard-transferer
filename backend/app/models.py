"""Database models. All timestamps are UTC, timezone-aware."""

import uuid

from sqlalchemy import DateTime, ForeignKey, Index, String, Text
from sqlalchemy.orm import Mapped, mapped_column

from .database import Base


def _uuid() -> str:
    return str(uuid.uuid4())


class Device(Base):
    __tablename__ = "devices"

    id: Mapped[str] = mapped_column(String(36), primary_key=True)
    name: Mapped[str] = mapped_column(String(200), nullable=False)
    platform: Mapped[str | None] = mapped_column(String(100), nullable=True)
    # Stored as timezone-aware datetimes; serialised as UTC ISO-8601.
    registered_at: Mapped[object] = mapped_column(
        DateTime(timezone=True), nullable=False
    )
    last_seen_at: Mapped[object] = mapped_column(
        DateTime(timezone=True), nullable=False
    )


class Entry(Base):
    __tablename__ = "entries"

    id: Mapped[str] = mapped_column(String(36), primary_key=True)
    device_id: Mapped[str] = mapped_column(
        String(36), ForeignKey("devices.id"), nullable=False
    )
    content: Mapped[str] = mapped_column(Text, nullable=False)
    client_created_at: Mapped[object] = mapped_column(
        DateTime(timezone=True), nullable=False
    )
    server_received_at: Mapped[object] = mapped_column(
        DateTime(timezone=True), nullable=False
    )

    __table_args__ = (
        Index("ix_entries_server_received_at", "server_received_at"),
    )
