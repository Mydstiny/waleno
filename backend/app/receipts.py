"""Bounded restart receipts. Only server-generated request digests are stored."""
import hashlib
import os
import sqlite3
import time
from contextlib import closing
from pathlib import Path

from .settings import settings

TTL = 24 * 3600
LIMIT = 16384


def _key(request: str) -> bytes:
    return hashlib.sha256(request.encode()).digest()


def _path() -> Path:
    return Path(settings.storage_dir) / '.task-receipts.sqlite3'


def remember(request: str, item: str, cancelled: bool = False) -> None:
    if not settings.download_enabled:
        return
    path = _path()
    path.parent.mkdir(parents=True, exist_ok=True)
    now = int(time.time())
    with closing(sqlite3.connect(path)) as con, con:
        con.execute('CREATE TABLE IF NOT EXISTS receipts '
                    '(digest BLOB PRIMARY KEY, item TEXT, cancelled INTEGER, created INTEGER)')
        con.execute('CREATE TABLE IF NOT EXISTS completed (digest BLOB PRIMARY KEY REFERENCES receipts(digest) '
                    'ON DELETE CASCADE, identity TEXT NOT NULL)')
        con.execute('PRAGMA foreign_keys=ON')
        con.execute('DELETE FROM receipts WHERE created < ?', (now - TTL,))
        con.execute('INSERT OR REPLACE INTO receipts VALUES(?,?,?,?)',
                    (_key(request), item, int(cancelled), now))
        con.execute('DELETE FROM receipts WHERE rowid IN '
                    '(SELECT rowid FROM receipts ORDER BY rowid DESC LIMIT -1 OFFSET ?)', (LIMIT,))


def lookup(request: str) -> tuple[str, bool] | None:
    path = _path()
    if not settings.download_enabled or not path.is_file():
        return None
    with closing(sqlite3.connect(path)) as con:
        row = con.execute('SELECT item,cancelled FROM receipts WHERE digest=? AND created>=?',
                          (_key(request), int(time.time()) - TTL)).fetchone()
    return (row[0], bool(row[1])) if row else None


def _identity(path: Path) -> str:
    info = path.stat()
    return f'{info.st_dev}:{info.st_ino}:{info.st_size}:{info.st_mtime_ns}'


def touch(path: Path) -> None:
    """Keep completed requests valid when only the cache access marker changes."""
    before = _identity(path)
    os.utime(path, None)
    if _path().is_file():
        try:
            with closing(sqlite3.connect(_path())) as con, con:
                after = _identity(path)
                if before.rsplit(':', 1)[0] == after.rsplit(':', 1)[0]:
                    con.execute('UPDATE completed SET identity=? WHERE identity=?', (after, before))
        except sqlite3.Error:
            return


def published(requests: set[str], path: Path) -> None:
    """Bind completed requests to the exact atomic file generation, never just its name."""
    if not settings.download_enabled or not _path().is_file():
        return
    try:
        identity = _identity(path)
        with closing(sqlite3.connect(_path())) as con, con:
            con.executemany(
                'INSERT OR REPLACE INTO completed SELECT digest,? FROM receipts '
                'WHERE digest=? AND cancelled=0', [(identity, _key(request)) for request in requests])
    except (OSError, sqlite3.Error):
        # The atomic rename is already committed. Recovery will require resubmission.
        return


def matches(request: str, path: Path) -> bool:
    try:
        with closing(sqlite3.connect(_path())) as con:
            row = con.execute('SELECT identity FROM completed WHERE digest=?', (_key(request),)).fetchone()
        return row is not None and row[0] == _identity(path)
    except (OSError, sqlite3.Error):
        return False
