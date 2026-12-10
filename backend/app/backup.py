"""SQLite online backup / restore helpers.

Backup uses SQLite's own online backup API (sqlite3.Connection.backup),
which copies a live database — including any WAL content — into a
consistent snapshot without stopping the server. Do NOT back up by
copying only the live .db file: entries still sitting in the -wal file
would be silently lost.

Restore replaces the live database file set. Stale -wal/-shm files
belonging to the old database MUST be removed first, or the restored
.db could be corrupted / resurrected with old data.

Usable from the NAS via the container, e.g.:
    docker compose exec clipboard python -m app.backup backup \\
        /data/clipboard.db /data/clipboard-backup.db
    docker compose stop clipboard
    docker compose exec ...  # (restore is done on the host, see DEPLOY.md)
    python -m app.backup restore clipboard-backup.db data/clipboard.db

Also usable as a library: backup_database() / restore_database().
"""

import argparse
import shutil
import sqlite3
import sys
from pathlib import Path


def backup_database(source: str | Path, dest: str | Path) -> Path:
    """Online backup of a live SQLite file to ``dest`` (overwritten).

    Returns the destination path. Raises FileNotFoundError if the
    source does not exist.
    """
    source = Path(source)
    dest = Path(dest)
    if not source.exists():
        raise FileNotFoundError(f"database not found: {source}")
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.exists():
        dest.unlink()
    src = sqlite3.connect(f"file:{source}?mode=ro", uri=True)
    try:
        dst = sqlite3.connect(dest)
        try:
            src.backup(dst)
        finally:
            dst.close()
    finally:
        src.close()
    return dest


def restore_database(backup: str | Path, dest: str | Path) -> Path:
    """Restore ``backup`` over the live database at ``dest``.

    The caller must have stopped the server first (see DEPLOY.md).
    Verifies the backup with PRAGMA integrity_check, then replaces
    the .db file and removes any stale -wal/-shm siblings of ``dest``.
    Returns the destination path.
    """
    backup = Path(backup)
    dest = Path(dest)
    if not backup.exists():
        raise FileNotFoundError(f"backup not found: {backup}")
    check = sqlite3.connect(f"file:{backup}?mode=ro", uri=True)
    try:
        try:
            row = check.execute("PRAGMA integrity_check").fetchone()
        except sqlite3.DatabaseError as exc:
            raise ValueError(
                f"backup failed integrity check: not a valid SQLite "
                f"database: {backup}"
            ) from exc
    finally:
        check.close()
    if row is None or row[0] != "ok":
        raise ValueError(f"backup failed integrity check: {backup} ({row})")
    dest.parent.mkdir(parents=True, exist_ok=True)
    for suffix in ("", "-wal", "-shm"):
        sibling = Path(str(dest) + suffix)
        if sibling.exists():
            sibling.unlink()
    shutil.copyfile(backup, dest)
    return dest


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    p_backup = sub.add_parser("backup", help="online backup of a live DB")
    p_backup.add_argument("source", help="live database file")
    p_backup.add_argument("dest", help="backup file to write")
    p_restore = sub.add_parser(
        "restore", help="restore a backup over a stopped DB"
    )
    p_restore.add_argument("backup", help="backup file")
    p_restore.add_argument("dest", help="live database file to replace")
    args = parser.parse_args(argv)
    if args.command == "backup":
        path = backup_database(args.source, args.dest)
        print(f"backed up to {path}")
    else:
        path = restore_database(args.backup, args.dest)
        print(f"restored to {path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
