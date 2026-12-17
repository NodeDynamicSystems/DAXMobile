"""People, their devices and their permissions.

The owner signs in with DAX_API_TOKEN (unchanged). Everyone else is invited from the app:
the owner creates the person, sets their switches, and gets a one-time invite code. Redeeming
the code on a phone gives that phone its own token. Only a SHA-256 hash of each token or
code is stored, so the database alone can't be used to sign in.
"""
from __future__ import annotations

import hashlib
import json
import os
import secrets
import sqlite3
import time
import uuid
from datetime import datetime

from .config import Settings

INVITE_TTL = 48 * 3600
ROLES = ("owner", "admin", "member", "guest", "custom")
MANAGE_PEOPLE = "people.manage"     # owner-granted: an admin who can look after people
EMERGENCY_SIGNOUT = "owner.emergency_signout"   # owner-granted: an admin who may sign out the owner's devices


def _hash(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()


class Accounts:
    def __init__(self, settings: Settings):
        os.makedirs(settings.data_dir, exist_ok=True)
        self._db = sqlite3.connect(os.path.join(settings.data_dir, "accounts.db"), check_same_thread=False)
        self._db.row_factory = sqlite3.Row
        self._db.executescript("""
            CREATE TABLE IF NOT EXISTS users (
                id TEXT PRIMARY KEY, data TEXT NOT NULL, created_at REAL NOT NULL);
            CREATE TABLE IF NOT EXISTS devices (
                token_hash TEXT PRIMARY KEY, user_id TEXT NOT NULL, name TEXT NOT NULL,
                created_at REAL NOT NULL, last_used REAL);
            CREATE TABLE IF NOT EXISTS invites (
                code_hash TEXT PRIMARY KEY, user_id TEXT NOT NULL, expires_at REAL NOT NULL, used INTEGER NOT NULL DEFAULT 0);
        """)
        self._master_hash = _hash(settings.api_token)
        if self.get(OWNER_ID) is None:
            self.save({"id": OWNER_ID, "first_name": "Owner", "last_name": "", "role": "owner"})

    # ----- users -----

    def all(self) -> list[dict]:
        users = [json.loads(r["data"]) for r in self._db.execute("SELECT data FROM users ORDER BY created_at")]
        counts = dict(self._db.execute("SELECT user_id, COUNT(*) FROM devices GROUP BY user_id").fetchall())
        for u in users:
            u["devices"] = counts.get(u["id"], 0)
        return users

    def get(self, user_id: str) -> dict | None:
        row = self._db.execute("SELECT data FROM users WHERE id = ?", (user_id,)).fetchone()
        return json.loads(row["data"]) if row else None

    def save(self, data: dict) -> dict:
        user = normalize_user(data)
        if user["id"] == OWNER_ID:
            user["role"] = "owner"
            user["active"] = True
        elif user["role"] == "owner":
            user["role"] = "admin"      # there is exactly one owner
        exists = self.get(user["id"]) is not None
        if exists:
            self._db.execute("UPDATE users SET data = ? WHERE id = ?", (json.dumps(user), user["id"]))
        else:
            self._db.execute("INSERT INTO users (id, data, created_at) VALUES (?,?,?)",
                             (user["id"], json.dumps(user), time.time()))
        self._db.commit()
        return user

    def delete(self, user_id: str) -> None:
        if user_id == OWNER_ID:
            raise ValueError("The owner can't be removed.")
        self._db.execute("DELETE FROM users WHERE id = ?", (user_id,))
        self._db.execute("DELETE FROM devices WHERE user_id = ?", (user_id,))
        self._db.execute("DELETE FROM invites WHERE user_id = ?", (user_id,))
        self._db.commit()

    # ----- sign-in -----

    def authenticate(self, token: str) -> dict | None:
        """The user a bearer token belongs to, or None."""
        token_hash = _hash(token)
        if secrets.compare_digest(token_hash, self._master_hash):
            return self.get(OWNER_ID)
        row = self._db.execute("SELECT user_id FROM devices WHERE token_hash = ?", (token_hash,)).fetchone()
        if row is None:
            return None
        user = self.get(row["user_id"])
        if user is None or not user.get("active", True):
            return None
        self._db.execute("UPDATE devices SET last_used = ? WHERE token_hash = ?", (time.time(), token_hash))
        self._db.commit()
        return user

    def create_invite(self, user_id: str) -> dict:
        if self.get(user_id) is None:
            raise ValueError("No such person.")
        # 10 characters from an unambiguous alphabet: easy to type, ~50 bits.
        alphabet = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
        code = "".join(secrets.choice(alphabet) for _ in range(10))
        expires = time.time() + INVITE_TTL
        self._db.execute("INSERT INTO invites (code_hash, user_id, expires_at) VALUES (?,?,?)", (_hash(code), user_id, expires))
        self._db.commit()
        return {"code": code, "expires_at": expires}

    def is_master(self, token: str) -> bool:
        return secrets.compare_digest(_hash(token), self._master_hash)

    def issue_device(self, user_id: str, device_name: str) -> str:
        """A new device key for someone (used when the owner pairs with the master key)."""
        token = secrets.token_urlsafe(32)
        self._db.execute("INSERT INTO devices (token_hash, user_id, name, created_at) VALUES (?,?,?,?)",
                         (_hash(token), user_id, device_name[:80] or "iPhone", time.time()))
        self._db.commit()
        return token

    def redeem(self, code: str, device_name: str) -> tuple[str, dict] | None:
        normalized = code.strip().upper().replace("-", "").replace(" ", "")
        row = self._db.execute("SELECT user_id, expires_at, used FROM invites WHERE code_hash = ?",
                               (_hash(normalized),)).fetchone()
        if row is None or row["used"] or row["expires_at"] < time.time():
            return None
        user = self.get(row["user_id"])
        if user is None or not user.get("active", True):
            return None
        token = secrets.token_urlsafe(32)
        self._db.execute("UPDATE invites SET used = 1 WHERE code_hash = ?", (_hash(normalized),))
        self._db.execute("INSERT INTO devices (token_hash, user_id, name, created_at) VALUES (?,?,?,?)",
                         (_hash(token), user["id"], device_name[:80] or "iPhone", time.time()))
        self._db.commit()
        return token, user

    def devices(self, user_id: str | None = None) -> list[dict]:
        """Signed-in phones. The id is a short prefix of the token's hash, never the token."""
        sql = "SELECT token_hash, user_id, name, created_at, last_used FROM devices"
        rows = self._db.execute(sql + (" WHERE user_id = ?" if user_id else "") + " ORDER BY last_used DESC",
                                (user_id,) if user_id else ())
        return [{"id": r["token_hash"][:16], "user_id": r["user_id"], "name": r["name"],
                 "created_at": r["created_at"], "last_used": r["last_used"]} for r in rows]

    def device_owner(self, device_id: str) -> str | None:
        if len(device_id) != 16:
            return None
        row = self._db.execute("SELECT user_id FROM devices WHERE substr(token_hash, 1, 16) = ?", (device_id,)).fetchone()
        return row["user_id"] if row else None

    def revoke_device(self, device_id: str) -> bool:
        cur = self._db.execute("DELETE FROM devices WHERE substr(token_hash, 1, 16) = ?", (device_id,))
        self._db.commit()
        return cur.rowcount > 0

    @staticmethod
    def device_id(token: str) -> str:
        return _hash(token)[:16]

    def revoke_devices(self, user_id: str) -> int:
        cur = self._db.execute("DELETE FROM devices WHERE user_id = ?", (user_id,))
        self._db.commit()
        return cur.rowcount


OWNER_ID = "owner"


def normalize_user(data: dict) -> dict:
    perms = data.get("permissions") or {}
    schedule = data.get("schedule")
    if schedule is not None:
        schedule = {
            "days": sorted({int(d) for d in schedule.get("days", []) if 1 <= int(d) <= 7}),
            "start_minutes": max(0, min(1439, int(schedule.get("start_minutes", 0)))),
            "end_minutes": max(0, min(1440, int(schedule.get("end_minutes", 1440)))),
        }
    role = data.get("role") if data.get("role") in ROLES else "member"
    return {
        "id": str(data.get("id") or uuid.uuid4()),
        "first_name": str(data.get("first_name") or "").strip()[:60],
        "last_name": str(data.get("last_name") or "").strip()[:60],
        "role": role,
        "permissions": {str(k): bool(v) for k, v in perms.items()} if isinstance(perms, dict) else {},
        "schedule": schedule,
        "active": bool(data.get("active", True)),
        "face_enrolled": bool(data.get("face_enrolled", False)),
        "photo": data.get("photo") if isinstance(data.get("photo"), str) and len(data.get("photo")) < 400_000 else None,
        "photo_source": data.get("photo_source"),
        "deletion": _deletion(data.get("deletion")),
    }


DELETION_DELAY = 180 * 86400     # data is kept this long after someone asks for it to be deleted


def _deletion(value) -> dict | None:
    if not isinstance(value, dict) or not value.get("requested_at"):
        return None
    requested = float(value["requested_at"])
    return {"requested_at": requested,
            "purge_after": float(value.get("purge_after") or requested + DELETION_DELAY),
            "hold": bool(value.get("hold", False)),
            "hold_reason": (str(value.get("hold_reason") or "").strip()[:200] or None)}


# ----- permission checks -----

def is_owner(user: dict) -> bool:
    return user.get("role") == "owner"


def allows(user: dict, resource: str) -> bool:
    """Owner and admin may do everything (people management needs MANAGE_PEOPLE too); others need the switch."""
    if user.get("role") in ("owner", "admin"):
        return True
    return bool(user.get("permissions", {}).get(resource))


def within_schedule(user: dict, now: datetime | None = None) -> bool:
    schedule = user.get("schedule")
    if not schedule or user.get("role") in ("owner", "admin"):
        return True
    now = now or datetime.now()
    weekday = (now.isoweekday() % 7) + 1          # Sunday = 1 … Saturday = 7, like iOS
    minutes = now.hour * 60 + now.minute
    return weekday in schedule["days"] and schedule["start_minutes"] <= minutes < schedule["end_minutes"]


def public_user(user: dict) -> dict:
    """What the app needs about a person (never tokens or codes)."""
    return {k: user.get(k) for k in ("id", "first_name", "last_name", "role", "permissions", "schedule",
                                      "active", "face_enrolled", "photo", "photo_source", "devices", "deletion")}
