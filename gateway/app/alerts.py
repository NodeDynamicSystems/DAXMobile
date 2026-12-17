"""Alert store (SQLite) and ntfy push forwarding."""
from __future__ import annotations

import logging
import os
import sqlite3
import time
import uuid

import httpx

from .config import Settings

log = logging.getLogger("dax.alerts")

_SCHEMA = """
CREATE TABLE IF NOT EXISTS alerts (
    id TEXT PRIMARY KEY,
    severity TEXT NOT NULL,
    title TEXT NOT NULL,
    message TEXT NOT NULL,
    source TEXT NOT NULL,
    dedupe_key TEXT,
    created_at REAL NOT NULL,
    acknowledged INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS alerts_dedupe ON alerts(dedupe_key, acknowledged);
"""


class AlertStore:
    def __init__(self, settings: Settings):
        os.makedirs(settings.data_dir, exist_ok=True)
        self._db = sqlite3.connect(os.path.join(settings.data_dir, "alerts.db"), check_same_thread=False)
        self._db.row_factory = sqlite3.Row
        self._db.executescript(_SCHEMA)
        self._ntfy_url = settings.ntfy_url
        self._ntfy_token = settings.ntfy_token
        self._http = httpx.AsyncClient(timeout=10)

    def list(self, include_acknowledged: bool = True, limit: int = 200) -> list[dict]:
        sql = "SELECT * FROM alerts"
        if not include_acknowledged:
            sql += " WHERE acknowledged = 0"
        sql += " ORDER BY created_at DESC LIMIT ?"
        return [self._row(r) for r in self._db.execute(sql, (limit,))]

    def active_count(self) -> int:
        return self._db.execute("SELECT COUNT(*) FROM alerts WHERE acknowledged = 0").fetchone()[0]

    def acknowledge(self, alert_id: str) -> bool:
        cur = self._db.execute("UPDATE alerts SET acknowledged = 1 WHERE id = ?", (alert_id,))
        self._db.commit()
        return cur.rowcount > 0

    def unacknowledge(self, alert_id: str) -> bool:
        cur = self._db.execute("UPDATE alerts SET acknowledged = 0 WHERE id = ?", (alert_id,))
        self._db.commit()
        return cur.rowcount > 0

    def resolve(self, dedupe_key: str) -> None:
        """Auto-acknowledge open alerts for something that has recovered."""
        self._db.execute("UPDATE alerts SET acknowledged = 1 WHERE dedupe_key = ? AND acknowledged = 0", (dedupe_key,))
        self._db.commit()

    async def raise_alert(self, severity: str, title: str, message: str, source: str,
                          dedupe_key: str | None = None, push: bool = True) -> dict:
        alert = {
            "id": uuid.uuid4().hex[:12],
            "severity": severity,
            "title": title,
            "message": message,
            "source": source,
            "created_at": time.time(),
            "acknowledged": False,
        }
        self._db.execute(
            "INSERT INTO alerts (id, severity, title, message, source, dedupe_key, created_at) VALUES (?,?,?,?,?,?,?)",
            (alert["id"], severity, title, message, source, dedupe_key, alert["created_at"]),
        )
        self._db.execute("DELETE FROM alerts WHERE created_at < ?", (time.time() - 30 * 86400,))
        self._db.commit()
        if push:
            await self.push(title, message, severity)
        return alert

    async def push(self, title: str, message: str, severity: str = "info") -> None:
        if not self._ntfy_url:
            return
        # JSON publishing (POST to the server root) handles non-ASCII titles cleanly.
        server, _, topic = self._ntfy_url.rstrip("/").rpartition("/")
        payload = {
            "topic": topic,
            "title": title,
            "message": message or title,
            "priority": {"critical": 5, "warning": 4}.get(severity, 3),
            "tags": [{"critical": "rotating_light", "warning": "warning"}.get(severity, "information_source")],
        }
        headers = {"Authorization": f"Bearer {self._ntfy_token}"} if self._ntfy_token else {}
        try:
            r = await self._http.post(server + "/", json=payload, headers=headers)
            r.raise_for_status()
        except httpx.HTTPError as exc:
            log.warning("ntfy push failed: %s", exc)

    @staticmethod
    def _row(row: sqlite3.Row) -> dict:
        return {
            "id": row["id"],
            "severity": row["severity"],
            "title": row["title"],
            "message": row["message"],
            "source": row["source"],
            "created_at": row["created_at"],
            "acknowledged": bool(row["acknowledged"]),
            "sentry": _sentry_ref(row["dedupe_key"]),
        }


def _sentry_ref(dedupe_key: str | None) -> dict | None:
    """Sentry alerts point at the device they're about, so the app can offer Approve / Deny."""
    if not dedupe_key or not dedupe_key.startswith("sentry:"):
        return None
    _, machine_id, device_id = dedupe_key.split(":", 2)
    return {"machine_id": machine_id, "device_id": device_id}
