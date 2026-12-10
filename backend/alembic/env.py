"""Alembic environment. Used both by the `alembic` CLI (alembic.ini)
and programmatically by app.database.init_db() on server startup.

For the in-memory test database (DATABASE_URL=sqlite://) the shared
engine from app.database is reused — a fresh engine would point at a
different, empty in-memory database. For file databases a new engine
is created from the configured URL.
"""

import sys
from logging.config import fileConfig
from pathlib import Path

from sqlalchemy import engine_from_config, pool

from alembic import context

BACKEND_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(BACKEND_DIR))

from app.config import settings  # noqa: E402
from app.database import Base  # noqa: E402
from app import models  # noqa: E402,F401  (registers tables on Base)

config = context.config

# The URL is set programmatically by init_db(); alembic.ini is only a
# fallback for CLI use.
config.set_main_option("sqlalchemy.url", settings.database_url)

if config.config_file_name is not None:
    try:
        fileConfig(config.config_file_name)
    except Exception:
        pass

target_metadata = Base.metadata


def run_migrations_offline() -> None:
    url = config.get_main_option("sqlalchemy.url")
    context.configure(
        url=url,
        target_metadata=target_metadata,
        literal_binds=True,
        dialect_opts={"paramstyle": "named"},
    )
    with context.begin_transaction():
        context.run_migrations()


def run_migrations_online() -> None:
    if settings.database_url == "sqlite://":
        from app.database import engine as app_engine

        connectable = app_engine
    else:
        connectable = engine_from_config(
            config.get_section(config.config_ini_section, {}),
            prefix="sqlalchemy.",
            poolclass=pool.NullPool,
        )
    with connectable.connect() as connection:
        context.configure(connection=connection, target_metadata=target_metadata)
        with context.begin_transaction():
            context.run_migrations()


if context.is_offline_mode():
    run_migrations_offline()
else:
    run_migrations_online()
