"""DAX Sentry: notice USB devices and network links that aren't yours.

A small agent on each server, computer and laptop reports what is plugged in. The gateway
keeps a device database: each device is approved or denied, on one machine or on all of them.
Anything new or denied raises a critical alert; with enforcement on, the agent also switches
unapproved USB devices off. If an
agent stops reporting (unplugged, killed, machine off), that raises an alert too.

Each machine is enrolled once and gets its own key. A new machine starts in learning mode:
whatever is connected when its agent first reports is trusted, so you aren't flooded.
"""
from __future__ import annotations

import hashlib
import os
import secrets
import sqlite3
import time
import uuid

from .config import Settings

SILENT_AFTER = 5 * 60          # an agent that hasn't reported for this long is flagged


def _hash(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()


class Sentry:
    def __init__(self, settings: Settings):
        os.makedirs(settings.data_dir, exist_ok=True)
        self._db = sqlite3.connect(os.path.join(settings.data_dir, "sentry.db"), check_same_thread=False)
        self._db.row_factory = sqlite3.Row
        self._db.executescript("""
            CREATE TABLE IF NOT EXISTS machines (
                id TEXT PRIMARY KEY, name TEXT NOT NULL, key_hash TEXT UNIQUE NOT NULL, platform TEXT,
                created_at REAL NOT NULL, last_seen REAL, learning INTEGER NOT NULL DEFAULT 1,
                silent_alerted INTEGER NOT NULL DEFAULT 0, enforce INTEGER NOT NULL DEFAULT 0);
            CREATE TABLE IF NOT EXISTS trusted (
                machine_id TEXT NOT NULL, device_id TEXT NOT NULL, kind TEXT NOT NULL, description TEXT,
                trusted_at REAL NOT NULL, decision TEXT NOT NULL DEFAULT 'allow', note TEXT,
                PRIMARY KEY (machine_id, device_id));
            CREATE TABLE IF NOT EXISTS events (
                id TEXT PRIMARY KEY, machine_id TEXT NOT NULL, at REAL NOT NULL, kind TEXT NOT NULL,
                action TEXT NOT NULL, device_id TEXT NOT NULL, description TEXT, trusted INTEGER NOT NULL);
            CREATE INDEX IF NOT EXISTS events_at ON events(at);
        """)
        self._migrate()

    ANY = "*"          # a decision for every machine

    def _migrate(self) -> None:
        cols = {r[1] for r in self._db.execute("PRAGMA table_info(trusted)")}
        if "decision" not in cols:
            self._db.execute("ALTER TABLE trusted ADD COLUMN decision TEXT NOT NULL DEFAULT 'allow'")
            self._db.execute("ALTER TABLE trusted ADD COLUMN note TEXT")
        if "enforce" not in {r[1] for r in self._db.execute("PRAGMA table_info(machines)")}:
            self._db.execute("ALTER TABLE machines ADD COLUMN enforce INTEGER NOT NULL DEFAULT 0")
        self._db.commit()

    # ----- machines -----

    def enroll(self, name: str) -> tuple[dict, str]:
        """Add a machine. Returns it and its agent key (shown once)."""
        key = "sentry_" + secrets.token_urlsafe(32)
        machine = {"id": uuid.uuid4().hex[:10], "name": name.strip()[:60] or "Machine", "created_at": time.time()}
        # Blocking is on from the start: learning approves what's connected now, and anything
        # plugged in later stays switched off until you approve it.
        self._db.execute("INSERT INTO machines (id, name, key_hash, created_at, enforce) VALUES (?,?,?,?,1)",
                         (machine["id"], machine["name"], _hash(key), machine["created_at"]))
        self._db.commit()
        return self.machine(machine["id"]), key

    def machine_for_key(self, key: str) -> dict | None:
        row = self._db.execute("SELECT * FROM machines WHERE key_hash = ?", (_hash(key),)).fetchone()
        return self._machine(row) if row else None

    def machine(self, machine_id: str) -> dict | None:
        row = self._db.execute("SELECT * FROM machines WHERE id = ?", (machine_id,)).fetchone()
        return self._machine(row) if row else None

    def machines(self) -> list[dict]:
        return [self._machine(r) for r in self._db.execute("SELECT * FROM machines ORDER BY name")]

    def _machine(self, row: sqlite3.Row) -> dict:
        now = time.time()
        trusted = self._db.execute("SELECT COUNT(*) FROM trusted WHERE machine_id = ? AND decision = 'allow'",
                                   (row["id"],)).fetchone()[0]
        return {"id": row["id"], "name": row["name"], "platform": row["platform"], "created_at": row["created_at"],
                "last_seen": row["last_seen"], "learning": bool(row["learning"]), "trusted_count": trusted,
                "enforce": bool(row["enforce"]),
                "online": bool(row["last_seen"]) and now - row["last_seen"] < SILENT_AFTER}

    def remove(self, machine_id: str) -> bool:
        cur = self._db.execute("DELETE FROM machines WHERE id = ?", (machine_id,))
        self._db.execute("DELETE FROM trusted WHERE machine_id = ?", (machine_id,))
        self._db.commit()
        return cur.rowcount > 0

    def set_learning(self, machine_id: str, learning: bool) -> None:
        self._db.execute("UPDATE machines SET learning = ? WHERE id = ?", (int(learning), machine_id))
        self._db.commit()

    def set_enforce(self, machine_id: str, enforce: bool) -> None:
        self._db.execute("UPDATE machines SET enforce = ? WHERE id = ?", (int(enforce), machine_id))
        self._db.commit()

    def seen(self, machine_id: str, platform: str | None) -> bool:
        """Record a report. Returns True if the machine had been flagged as silent (it's back)."""
        row = self._db.execute("SELECT silent_alerted FROM machines WHERE id = ?", (machine_id,)).fetchone()
        self._db.execute("UPDATE machines SET last_seen = ?, platform = COALESCE(?, platform), silent_alerted = 0 "
                         "WHERE id = ?", (time.time(), platform, machine_id))
        self._db.commit()
        return bool(row and row["silent_alerted"])

    def newly_silent(self) -> list[dict]:
        """Machines that stopped reporting and haven't been alerted about yet."""
        cutoff = time.time() - SILENT_AFTER
        rows = self._db.execute("SELECT * FROM machines WHERE last_seen IS NOT NULL AND last_seen < ? "
                                "AND silent_alerted = 0", (cutoff,)).fetchall()
        for r in rows:
            self._db.execute("UPDATE machines SET silent_alerted = 1 WHERE id = ?", (r["id"],))
        self._db.commit()
        return [self._machine(r) for r in rows]

    # ----- devices -----

    def decision(self, machine_id: str, device_id: str) -> str | None:
        """'allow', 'deny' or None (unknown). A decision for this machine beats one for all machines;
        a deny anywhere that applies wins over an allow at the same level."""
        rows = self._db.execute("SELECT machine_id, decision FROM trusted WHERE device_id = ? AND machine_id IN (?, ?)",
                                (device_id, machine_id, self.ANY)).fetchall()
        for scope in (machine_id, self.ANY):
            here = {r["decision"] for r in rows if r["machine_id"] == scope}
            if here:
                return "deny" if "deny" in here else "allow"
        return None

    def is_trusted(self, machine_id: str, device_id: str) -> bool:
        return self.decision(machine_id, device_id) == "allow"

    def decide(self, machine_id: str, device_id: str, kind: str, description: str | None,
               decision: str = "allow", note: str | None = None) -> None:
        self._db.execute("INSERT OR REPLACE INTO trusted VALUES (?,?,?,?,?,?,?)",
                         (machine_id, device_id, kind, (description or "")[:200], time.time(), decision, (note or "")[:200] or None))
        self._db.commit()

    def trust(self, machine_id: str, device_id: str, kind: str, description: str | None) -> None:
        self.decide(machine_id, device_id, kind, description, "allow")

    def forget(self, machine_id: str, device_id: str) -> bool:
        cur = self._db.execute("DELETE FROM trusted WHERE machine_id = ? AND device_id = ?", (machine_id, device_id))
        self._db.commit()
        return cur.rowcount > 0

    untrust = forget

    def database(self) -> list[dict]:
        """Every decision, for the device database screen."""
        return [dict(r) for r in self._db.execute(
            "SELECT machine_id, device_id, kind, description, decision, note, trusted_at AS decided_at "
            "FROM trusted ORDER BY decision DESC, kind, description")]

    def trusted(self, machine_id: str) -> list[dict]:
        return [d for d in self.database() if d["machine_id"] in (machine_id, self.ANY)]

    def to_block(self, machine_id: str, devices: list[tuple[str, str]]) -> list[str]:
        """USB devices the agent should switch off: denied ones, and unknown ones when enforcing."""
        machine = self.machine(machine_id)
        enforce = bool(machine and machine["enforce"])
        out = []
        for kind, device_id in devices:
            if kind != "usb":
                continue
            d = self.decision(machine_id, device_id)
            if d == "deny" or (enforce and d is None):
                out.append(device_id)
        return out

    def to_allow(self, machine_id: str, devices: list[tuple[str, str]]) -> list[str]:
        """Approved USB devices the agent should make sure are switched on (e.g. just approved)."""
        return [d for k, d in devices if k == "usb" and self.decision(machine_id, d) == "allow"]

    def record(self, machine_id: str, kind: str, action: str, device_id: str, description: str, trusted: bool) -> dict:
        event = {"id": uuid.uuid4().hex[:12], "machine_id": machine_id, "at": time.time(), "kind": kind,
                 "action": action, "device_id": device_id, "description": description[:200], "trusted": trusted}
        self._db.execute("INSERT INTO events VALUES (?,?,?,?,?,?,?,?)", tuple(event.values()))
        self._db.execute("DELETE FROM events WHERE at < ?", (time.time() - 90 * 86400,))
        self._db.commit()
        return event

    def events(self, limit: int = 100, machine_id: str | None = None) -> list[dict]:
        sql = "SELECT * FROM events" + (" WHERE machine_id = ?" if machine_id else "") + " ORDER BY at DESC LIMIT ?"
        rows = self._db.execute(sql, ((machine_id, limit) if machine_id else (limit,)))
        return [dict(r) | {"trusted": bool(r["trusted"])} for r in rows]

    def unknown_present(self, include_denied: bool = False) -> list[dict]:
        """Devices plugged in (and not unplugged since) that still need a decision.
        With include_denied, denied devices that are plugged in are included too."""
        rows = self._db.execute("""
            SELECT e.* FROM events e
            JOIN (SELECT machine_id, device_id, MAX(at) AS at FROM events GROUP BY machine_id, device_id) last
              ON e.machine_id = last.machine_id AND e.device_id = last.device_id AND e.at = last.at
            WHERE e.action IN ('added', 'link_up') ORDER BY e.at DESC""").fetchall()
        wanted = {None, "deny"} if include_denied else {None}
        return [dict(r) | {"trusted": False} for r in rows if self.decision(r["machine_id"], r["device_id"]) in wanted]
