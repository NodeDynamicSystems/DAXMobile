"""Activity log: who did what, and when. Kept for 180 days."""
from __future__ import annotations

import os
import sqlite3
import time
import uuid

from .config import Settings


class ActivityLog:
    def __init__(self, settings: Settings):
        os.makedirs(settings.data_dir, exist_ok=True)
        self._db = sqlite3.connect(os.path.join(settings.data_dir, "activity.db"), check_same_thread=False)
        self._db.row_factory = sqlite3.Row
        self._db.executescript("""
            CREATE TABLE IF NOT EXISTS activity (
                id TEXT PRIMARY KEY, at REAL NOT NULL, user_id TEXT, user_name TEXT NOT NULL,
                action TEXT NOT NULL, target TEXT NOT NULL, detail TEXT, via TEXT NOT NULL);
            CREATE INDEX IF NOT EXISTS activity_at ON activity(at);
        """)

    def add(self, user_id: str | None, user_name: str, action: str, target: str,
            detail: str | None = None, via: str = "app") -> None:
        self._db.execute("INSERT INTO activity VALUES (?,?,?,?,?,?,?,?)",
                         (uuid.uuid4().hex[:12], time.time(), user_id, user_name, action, target, detail, via))
        self._db.execute("DELETE FROM activity WHERE at < ?", (time.time() - 180 * 86400,))
        self._db.commit()

    def anonymize(self, user_id: str) -> None:
        """Keep the record of what happened, without the person's name."""
        self._db.execute("UPDATE activity SET user_id = NULL, user_name = 'Former member' WHERE user_id = ?", (user_id,))
        self._db.commit()

    def list(self, user_id: str | None = None, limit: int = 300) -> list[dict]:
        if user_id is None:
            rows = self._db.execute("SELECT * FROM activity ORDER BY at DESC LIMIT ?", (limit,))
        else:
            rows = self._db.execute("SELECT * FROM activity WHERE user_id = ? ORDER BY at DESC LIMIT ?", (user_id, limit))
        return [dict(r) for r in rows]


class Presence:
    """Who's home, as reported by each person's phone (a geofence around home)."""

    def __init__(self, settings: Settings):
        self._db = sqlite3.connect(os.path.join(settings.data_dir, "activity.db"), check_same_thread=False)
        self._db.row_factory = sqlite3.Row
        self._db.execute("CREATE TABLE IF NOT EXISTS presence (user_id TEXT PRIMARY KEY, home INTEGER NOT NULL, since REAL NOT NULL)")
        self._db.commit()

    def set(self, user_id: str, home: bool) -> bool:
        """Returns True if this changed the person's state."""
        row = self._db.execute("SELECT home FROM presence WHERE user_id = ?", (user_id,)).fetchone()
        if row is not None and bool(row["home"]) == home:
            return False
        self._db.execute("INSERT OR REPLACE INTO presence VALUES (?,?,?)", (user_id, int(home), time.time()))
        self._db.commit()
        return True

    def forget(self, user_id: str) -> None:
        self._db.execute("DELETE FROM presence WHERE user_id = ?", (user_id,))
        self._db.commit()

    def all(self) -> dict[str, dict]:
        return {r["user_id"]: {"home": bool(r["home"]), "since": r["since"]}
                for r in self._db.execute("SELECT * FROM presence")}
