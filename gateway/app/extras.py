"""Inbox, dashboard feeds (UPS/backups/certificates), Frigate cameras, quick links and the daily briefing."""
from __future__ import annotations

import json
import logging
import os
import sqlite3
import time
import uuid
from datetime import datetime

import httpx

from .config import Settings

log = logging.getLogger("dax.extras")


def _epoch(value) -> float | None:
    if value in (None, ""):
        return None
    if isinstance(value, (int, float)):
        return float(value)
    try:
        return datetime.fromisoformat(str(value).replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


# ---------------- Inbox ----------------

class Inbox:
    """Things DAX sends to your phone. Anything on the server can add an item with the API token."""

    def __init__(self, settings: Settings):
        os.makedirs(settings.data_dir, exist_ok=True)
        self._db = sqlite3.connect(os.path.join(settings.data_dir, "inbox.db"), check_same_thread=False)
        self._db.row_factory = sqlite3.Row
        self._db.executescript("""
            CREATE TABLE IF NOT EXISTS inbox (
                id TEXT PRIMARY KEY, kind TEXT NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL,
                created_at REAL NOT NULL, read INTEGER NOT NULL DEFAULT 0, sensitive INTEGER NOT NULL DEFAULT 0,
                source TEXT NOT NULL, link TEXT, attachment_name TEXT);
        """)
        columns = {r[1] for r in self._db.execute("PRAGMA table_info(inbox)")}
        if "user_id" not in columns:   # added when accounts arrived; NULL means the owner
            self._db.execute("ALTER TABLE inbox ADD COLUMN user_id TEXT")
            self._db.commit()

    def list(self, limit: int = 200, user_id: str = "owner") -> list[dict]:
        rows = self._db.execute(
            "SELECT * FROM inbox WHERE COALESCE(user_id, 'owner') = ? ORDER BY created_at DESC LIMIT ?", (user_id, limit))
        return [{
            "id": r["id"], "kind": r["kind"], "title": r["title"], "body": r["body"], "created_at": r["created_at"],
            "read": bool(r["read"]), "sensitive": bool(r["sensitive"]), "source": r["source"],
            "link": r["link"], "attachment_name": r["attachment_name"],
        } for r in rows]

    def add(self, title: str, body: str, kind: str = "message", sensitive: bool = False, source: str = "DAX",
            link: str | None = None, attachment_name: str | None = None, user_id: str = "owner") -> dict:
        item_id = uuid.uuid4().hex[:12]
        self._db.execute(
            "INSERT INTO inbox (id, kind, title, body, created_at, sensitive, source, link, attachment_name, user_id) "
            "VALUES (?,?,?,?,?,?,?,?,?,?)",
            (item_id, kind, title, body, time.time(), int(sensitive), source, link, attachment_name, user_id))
        self._db.execute("DELETE FROM inbox WHERE created_at < ?", (time.time() - 90 * 86400,))
        self._db.commit()
        return next(i for i in self.list(limit=5, user_id=user_id) if i["id"] == item_id)

    def set_read(self, item_id: str, read: bool, user_id: str = "owner") -> bool:
        cur = self._db.execute("UPDATE inbox SET read = ? WHERE id = ? AND COALESCE(user_id, 'owner') = ?",
                               (int(read), item_id, user_id))
        self._db.commit()
        return cur.rowcount > 0

    def forget_user(self, user_id: str) -> int:
        cur = self._db.execute("DELETE FROM inbox WHERE user_id = ?", (user_id,))
        self._db.commit()
        return cur.rowcount

    def delete(self, item_id: str, user_id: str = "owner") -> bool:
        cur = self._db.execute("DELETE FROM inbox WHERE id = ? AND COALESCE(user_id, 'owner') = ?", (item_id, user_id))
        self._db.commit()
        return cur.rowcount > 0


# ---------------- Dashboard feeds ----------------

class DashboardFeeds:
    """Reads the JSON files your existing DAX dashboard collectors already produce."""

    def __init__(self, settings: Settings):
        self.enabled = bool(settings.dashboard_url)
        self._client = httpx.AsyncClient(base_url=settings.dashboard_url, timeout=8,
                                         verify=settings.dashboard_verify_tls) if self.enabled else None

    async def _json(self, path: str) -> dict | None:
        assert self._client is not None
        try:
            r = await self._client.get(path)
            r.raise_for_status()
            return r.json()
        except (httpx.HTTPError, ValueError) as exc:
            log.warning("dashboard feed %s unavailable: %s", path, exc)
            return None

    async def ops(self) -> dict:
        if not self.enabled:
            return {"ups": None, "backups": None, "certificates": None, "updated": None}
        ups, backups, health = await self._json("/ups.json"), await self._json("/backup-health.json"), await self._json("/health.json")
        result: dict = {"ups": None, "backups": None, "certificates": None, "updated": time.time()}
        if ups and isinstance(ups.get("ups"), list):
            result["ups"] = [{
                "name": u.get("name", "UPS"), "health": u.get("health", "unknown"), "battery": u.get("battery"),
                "load": u.get("load"), "runtime": u.get("runtime"),
                "input_voltage": u.get("input_voltage"), "output_voltage": u.get("output_voltage"),
            } for u in ups["ups"]]
        if backups and isinstance(backups.get("vms"), list):
            result["backups"] = {
                "total": backups.get("total", len(backups["vms"])), "current": backups.get("current", 0),
                "overdue": backups.get("overdue", 0), "missing": backups.get("missing", 0),
                "archive_count": backups.get("archive_count", 0), "threshold_days": backups.get("threshold_days"),
                "vms": [{
                    "vmid": int(v.get("vmid", 0)), "name": v.get("name", "?"), "status": v.get("status", "unknown"),
                    "latest_backup": _epoch(v.get("latest_backup")), "age_days": v.get("age_days"),
                    "backup_size": v.get("backup_size"), "backup_host": v.get("backup_host"),
                } for v in backups["vms"]],
            }
        if health and isinstance(health.get("certificates"), list):
            result["certificates"] = [{
                "name": c.get("name", "?"), "hostname": c.get("hostname"),
                "expires": _epoch(c.get("expires")), "days": c.get("days"),
            } for c in health["certificates"]]
        return result


# ---------------- Frigate ----------------

class FrigateClient:
    def __init__(self, settings: Settings):
        self.enabled = bool(settings.frigate_url)
        self._client = httpx.AsyncClient(base_url=settings.frigate_url, timeout=10,
                                         verify=settings.frigate_verify_tls) if self.enabled else None

    async def cameras(self) -> list[dict]:
        if not self.enabled:
            return []
        assert self._client is not None
        config = (await self._client.get("/api/config")).raise_for_status().json()
        try:
            stats = (await self._client.get("/api/stats")).json().get("cameras", {})
        except (httpx.HTTPError, ValueError):
            stats = {}
        return [{
            "name": name,
            "label": (cam.get("ui") or {}).get("label") or None,
            "online": float((stats.get(name) or {}).get("camera_fps", 0) or 0) > 0,
        } for name, cam in (config.get("cameras") or {}).items() if cam.get("enabled", True)]

    async def events(self, limit: int = 30) -> list[dict]:
        if not self.enabled:
            return []
        assert self._client is not None
        events = (await self._client.get("/api/events", params={"limit": limit})).raise_for_status().json()
        return [{
            "id": e["id"], "camera": e.get("camera", "?"), "label": e.get("label", "object"),
            "score": (e.get("data") or {}).get("top_score") or e.get("top_score"),
            "start_time": e.get("start_time", time.time()), "has_snapshot": bool(e.get("has_snapshot")),
        } for e in events]

    async def image(self, path: str, params: dict | None = None) -> tuple[bytes, str]:
        assert self._client is not None
        r = await self._client.get(path, params=params)
        r.raise_for_status()
        return r.content, r.headers.get("content-type", "image/jpeg")


# ---------------- Quick links ----------------

def load_links(path: str) -> list[dict]:
    """Your private links file on the server, e.g. /data/links.json:
    [{"name": "Nextcloud", "subtitle": "Files", "url": "https://...", "symbol": "cloud.fill", "group": "Applications & Services"}]
    """
    if not path or not os.path.exists(path):
        return []
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
        return [l for l in data if isinstance(l, dict) and l.get("name") and l.get("url")]
    except (OSError, ValueError) as exc:
        log.warning("could not read links file %s: %s", path, exc)
        return []
