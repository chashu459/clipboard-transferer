"""SQLite engine/session handling. WAL mode for a single writer + readers.

The database is a local file only (a Docker volume on the NAS). It is
never shared over SMB or any network filesystem.

Schema changes are managed by Alembic (backend/alembic/). On startup,
init_db() brings the database to the latest migration:
- empty database -> run all migrations (creates the schema);
- existing M1 database created by the old create_all() code (tables
  present, no alembic_version row) -> stamp it at the initial
  migration, which matches that schema exactly, without touching data;
- already-migrated database -> upgrade to head (no-op if current).

busy_timeout is 10_000 ms: a writer waiting on SQLite's single writer
lock waits up to 10 s instead of the 5 s default before failing with
"database is locked"; create_entry additionally retries a locked
write (see main.py).
"""

import logging
from pathlib import Path

from sqlalchemy import create_engine, event, inspect
from sqlalchemy.orm import Session, declarative_base, sessionmaker
from sqlalchemy.pool import StaticPool

from .config import settings

logger = logging.getLogger("clipboard-transferer")

Base = declarative_base()

BUSY_TIMEOUT_MS = 10_000

if settings.database_url == "sqlite://":
    # In-memory DB (used by tests): one shared connection.
    engine = create_engine(
        settings.database_url,
        connect_args={"check_same_thread": False},
        poolclass=StaticPool,
    )
else:
    engine = create_engine(
        settings.database_url, connect_args={"check_same_thread": False}
    )


@event.listens_for(engine, "connect")
def _set_sqlite_pragma(dbapi_connection, _connection_record):
    cursor = dbapi_connection.cursor()
    cursor.execute("PRAGMA journal_mode=WAL")
    cursor.execute("PRAGMA foreign_keys=ON")
    cursor.execute(f"PRAGMA busy_timeout={BUSY_TIMEOUT_MS}")
    cursor.close()


SessionLocal = sessionmaker(bind=engine, autoflush=False, autocommit=False)


def get_db():
    db: Session = SessionLocal()
    try:
        yield db
    finally:
        db.close()


def _alembic_config():
    """Alembic config pointing at backend/alembic/ (no alembic.ini
    file needed at runtime; alembic.ini exists for CLI use)."""
    from alembic.config import Config

    backend_dir = Path(__file__).resolve().parent.parent
    cfg = Config()
    cfg.set_main_option("script_location", str(backend_dir / "alembic"))
    cfg.set_main_option("sqlalchemy.url", settings.database_url)
    return cfg


def init_db() -> None:
    # Import models so they are registered on Base before migrations
    # run (env.py also imports them for autogenerate).
    from . import models  # noqa: F401
    from alembic import command

    inspector = inspect(engine)
    tables = set(inspector.get_table_names())
    cfg = _alembic_config()
    if "alembic_version" in tables:
        command.upgrade(cfg, "head")
    elif tables & {"devices", "entries"}:
        # Legacy M1 database: tables exist but were created by
        # create_all(), so there is no version row. The initial
        # migration matches that schema exactly; stamp it instead of
        # re-running the CREATE TABLE statements.
        logger.info("stamping legacy M1 database at initial migration")
        command.stamp(cfg, "0001_initial")
        # Then bring it the rest of the way to head (later migrations
        # add columns the legacy schema does not have).
        command.upgrade(cfg, "head")
    else:
        command.upgrade(cfg, "head")


def shutdown_db() -> None:
    """Checkpoint the WAL and close pooled connections on shutdown.

    Best-effort: a failure here must never fail shutdown. Skipped for
    the in-memory test database (nothing to checkpoint, and disposing
    the StaticPool would destroy the shared test DB between tests).
    """
    if settings.database_url == "sqlite://":
        return
    try:
        from sqlalchemy import text

        with engine.connect() as conn:
            conn.execute(text("PRAGMA wal_checkpoint(TRUNCATE)"))
            conn.commit()
    except Exception:
        logger.warning("WAL checkpoint on shutdown failed", exc_info=True)
    try:
        engine.dispose()
    except Exception:
        logger.warning("engine dispose on shutdown failed", exc_info=True)
