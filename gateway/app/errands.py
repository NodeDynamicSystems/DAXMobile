"""Errands DAX remembers from conversations, and DAX's decision when a phone passes a store.

The phone only senses "I'm passing a grocery store". DAX decides whether that's worth a
notification, using errands it noted while talking with that person, their lists, the
time of day and how recently it last nudged them.
"""
from __future__ import annotations

import json
import os
import sqlite3
import time
import uuid
from datetime import datetime
from typing import Callable

from .config import Settings
from .lists import PLACES

COOLDOWN = 3 * 3600          # never nudge the same person for the same kind of place more often


class Errands:
    def __init__(self, settings: Settings):
        os.makedirs(settings.data_dir, exist_ok=True)
        self._db = sqlite3.connect(os.path.join(settings.data_dir, "errands.db"), check_same_thread=False)
        self._db.row_factory = sqlite3.Row
        self._db.executescript("""
            CREATE TABLE IF NOT EXISTS errands (
                id TEXT PRIMARY KEY, user_id TEXT NOT NULL, place TEXT NOT NULL, what TEXT NOT NULL,
                created_at REAL NOT NULL, done INTEGER NOT NULL DEFAULT 0);
            CREATE TABLE IF NOT EXISTS nudges (user_id TEXT NOT NULL, place TEXT NOT NULL, at REAL NOT NULL,
                PRIMARY KEY (user_id, place));
        """)

    def add(self, user_id: str, place: str, what: str) -> dict:
        item = {"id": uuid.uuid4().hex[:10], "user_id": user_id, "place": place, "what": what.strip()[:300],
                "created_at": time.time(), "done": False}
        self._db.execute("INSERT INTO errands VALUES (?,?,?,?,?,0)",
                         (item["id"], user_id, place, item["what"], item["created_at"]))
        self._db.commit()
        return item

    def open(self, user_id: str, place: str | None = None) -> list[dict]:
        sql, args = "SELECT * FROM errands WHERE user_id = ? AND done = 0", [user_id]
        if place:
            sql += " AND place = ?"
            args.append(place)
        return [dict(r) | {"done": False} for r in self._db.execute(sql + " ORDER BY created_at", args)]

    def complete(self, user_id: str, errand_id: str) -> bool:
        cur = self._db.execute("UPDATE errands SET done = 1 WHERE id = ? AND user_id = ?", (errand_id, user_id))
        self._db.commit()
        return cur.rowcount > 0

    def recently_nudged(self, user_id: str, place: str) -> bool:
        row = self._db.execute("SELECT at FROM nudges WHERE user_id = ? AND place = ?", (user_id, place)).fetchone()
        return bool(row) and time.time() - row["at"] < COOLDOWN

    def nudged(self, user_id: str, place: str) -> None:
        self._db.execute("INSERT OR REPLACE INTO nudges VALUES (?,?,?)", (user_id, place, time.time()))
        self._db.commit()

    def forget_user(self, user_id: str) -> None:
        self._db.execute("DELETE FROM errands WHERE user_id = ?", (user_id,))
        self._db.execute("DELETE FROM nudges WHERE user_id = ?", (user_id,))
        self._db.commit()


ERRAND_TOOLS: list[dict] = [
    {"type": "function", "function": {
        "name": "note_errand",
        "description": "Remember something the person needs to do at a kind of place, so you can remind them when "
                       "their phone passes one (e.g. pick up a prescription at a pharmacy, mail a parcel at a post "
                       "office, fill up at a gas station). Use it whenever the conversation mentions such a task.",
        "parameters": {"type": "object", "properties": {
            "place": {"type": "string", "enum": list(PLACES)},
            "what": {"type": "string", "description": "Short description, e.g. 'Pick up Alex's prescription'"},
        }, "required": ["place", "what"]}}},
    {"type": "function", "function": {
        "name": "list_errands",
        "description": "Open errands you noted for the person you're talking with.",
        "parameters": {"type": "object", "properties": {}}}},
    {"type": "function", "function": {
        "name": "complete_errand",
        "description": "Mark an errand done (by id from list_errands) when the person says it's handled.",
        "parameters": {"type": "object", "properties": {"id": {"type": "string"}}, "required": ["id"]}}},
]


def make_errand_tools(store: Errands, current_user_id: Callable[[], str]) -> dict:
    async def note(args: dict) -> dict:
        place = args.get("place")
        if place not in PLACES or not (args.get("what") or "").strip():
            return {"error": "place must be one of " + ", ".join(PLACES) + " and what is required"}
        return store.add(current_user_id(), place, args["what"])

    async def list_(_args: dict) -> list[dict]:
        return store.open(current_user_id())

    async def complete(args: dict) -> dict:
        return {"ok": store.complete(current_user_id(), str(args.get("id", "")))}

    return {"note_errand": note, "list_errands": list_, "complete_errand": complete}


PLACE_NAMES = {"grocery": "grocery store", "pharmacy": "pharmacy", "store": "hardware or general store",
               "gas": "gas station", "bakery": "bakery", "post_office": "post office"}


def decision_prompt(person: str, place: str, place_name: str, errands: list[dict], list_items: dict[str, list[str]],
                    moving_fast: bool) -> str:
    now = datetime.now().strftime("%A %H:%M")
    return (
        f"You are DAX, {person}'s home assistant. Their phone is passing {place_name!r}, a "
        f"{PLACE_NAMES.get(place, place)}, at {now}{' while driving' if moving_fast else ''}.\n"
        f"Errands you noted for this kind of place: {json.dumps([e['what'] for e in errands])}\n"
        f"Their lists that need this kind of place, with items left: {json.dumps(list_items)}\n\n"
        "Decide if a notification is worth it right now. Only notify for something they actually need here, "
        "and don't notify late at night unless it is urgent. Reply with JSON only: "
        '{"notify": true|false, "title": "...", "body": "..."}. Title under 40 characters, body one or two short '
        "sentences naming the items. If not notifying, title and body can be empty."
    )


def parse_decision(text: str) -> dict | None:
    start, end = text.find("{"), text.rfind("}")
    if start < 0 or end <= start:
        return None
    try:
        data = json.loads(text[start:end + 1])
    except ValueError:
        return None
    if not isinstance(data, dict) or "notify" not in data:
        return None
    return {"notify": bool(data["notify"]), "title": str(data.get("title") or "")[:80],
            "body": str(data.get("body") or "")[:400]}
