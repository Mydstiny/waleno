"""Persistent, item-level distribution holds and bounded policy reports."""
import sqlite3
import time
from contextlib import closing
from pathlib import Path

from .models import WorkshopReportReason, WorkshopReportSummary
from .settings import settings

_MAX_REPORT_KEYS = 10_000
_SCHEMA = """
CREATE TABLE IF NOT EXISTS withdrawn_workshop (
    workshop_id TEXT PRIMARY KEY,
    withdrawn_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS workshop_reports (
    workshop_id TEXT NOT NULL,
    reason TEXT NOT NULL,
    reports INTEGER NOT NULL,
    last_reported_at INTEGER NOT NULL,
    PRIMARY KEY (workshop_id, reason)
);
"""


class WorkshopWithdrawn(Exception):
    """Distribution has been disabled for this item."""


class ReportCapacityReached(Exception):
    """The bounded report inbox cannot accept another key."""


def _database_path() -> Path:
    if settings.moderation_db:
        return Path(settings.moderation_db)
    return Path(settings.storage_dir) / ".workshop-moderation.sqlite3"


def _open_for_write() -> sqlite3.Connection:
    database = _database_path()
    database.parent.mkdir(parents=True, exist_ok=True)
    connection = sqlite3.connect(database)
    try:
        connection.executescript(_SCHEMA)
    except BaseException:
        connection.close()
        raise
    return connection


def _open_if_present() -> sqlite3.Connection | None:
    database = _database_path().resolve()
    try:
        database.stat()
    except FileNotFoundError:
        return None
    return sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)


def require_available(workshop_id: str) -> None:
    connection = _open_if_present()
    if connection is None:
        return
    with closing(connection):
        if connection.execute(
            "SELECT 1 FROM withdrawn_workshop WHERE workshop_id = ?", (workshop_id,)
        ).fetchone():
            raise WorkshopWithdrawn()


def withdraw(workshop_id: str) -> None:
    with closing(_open_for_write()) as connection, connection:
        connection.execute(
            "INSERT OR IGNORE INTO withdrawn_workshop VALUES (?, ?)", (workshop_id, int(time.time()))
        )


def add_report(workshop_id: str, reason: WorkshopReportReason) -> None:
    with closing(_open_for_write()) as connection, connection:
        connection.execute("BEGIN IMMEDIATE")
        updated = connection.execute(
            "UPDATE workshop_reports SET reports = min(reports + 1, 1000000), last_reported_at = ?"
            " WHERE workshop_id = ? AND reason = ?",
            (int(time.time()), workshop_id, reason.value),
        )
        if updated.rowcount:
            return
        count, = connection.execute("SELECT count(*) FROM workshop_reports").fetchone()
        if count >= _MAX_REPORT_KEYS:
            raise ReportCapacityReached()
        connection.execute(
            "INSERT INTO workshop_reports VALUES (?, ?, 1, ?)", (workshop_id, reason.value, int(time.time()))
        )


def report_summaries(limit: int) -> list[WorkshopReportSummary]:
    connection = _open_if_present()
    if connection is None:
        return []
    with closing(connection):
        cursor = connection.execute(
            "SELECT r.workshop_id, r.reason, r.reports, r.last_reported_at, w.workshop_id IS NOT NULL"
            " FROM workshop_reports r LEFT JOIN withdrawn_workshop w USING (workshop_id)"
            " ORDER BY w.workshop_id IS NOT NULL, r.last_reported_at DESC, r.workshop_id, r.reason LIMIT ?",
            (limit,),
        )
        return [
            WorkshopReportSummary(workshop_id=i, reason=r, reports=n, last_reported_at=ts, withdrawn=bool(w))
            for i, r, n, ts, w in cursor
        ]
