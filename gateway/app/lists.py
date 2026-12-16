"""Lists DAX keeps for the owner: groceries, projects, packing, anything. Stored as JSON per list."""
from __future__ import annotations

import json
import os
import sqlite3
import time
import uuid

from .config import Settings

PLACES = ("grocery", "pharmacy", "store", "gas", "bakery", "post_office")


class ListStore:
    def __init__(self, settings: Settings):
        os.makedirs(settings.data_dir, exist_ok=True)
        self._db = sqlite3.connect(os.path.join(settings.data_dir, "lists.db"), check_same_thread=False)
        self._db.execute("CREATE TABLE IF NOT EXISTS lists (id TEXT PRIMARY KEY, data TEXT NOT NULL, updated_at REAL NOT NULL)")
        self._db.commit()

    def all(self) -> list[dict]:
        rows = self._db.execute("SELECT data FROM lists ORDER BY updated_at DESC")
        return [json.loads(r[0]) for r in rows]

    def get(self, list_id: str) -> dict | None:
        row = self._db.execute("SELECT data FROM lists WHERE id = ?", (list_id,)).fetchone()
        return json.loads(row[0]) if row else None

    def find(self, name_or_id: str) -> dict | None:
        """By id, exact title, or a title that contains the words (case-insensitive)."""
        if (found := self.get(name_or_id)) is not None:
            return found
        wanted = name_or_id.strip().lower()
        lists = self.all()
        return (next((l for l in lists if l["title"].lower() == wanted), None)
                or next((l for l in lists if wanted in l["title"].lower() or l["title"].lower() in wanted), None))

    def put(self, data: dict) -> dict:
        data = normalize(data)
        self._db.execute("INSERT OR REPLACE INTO lists (id, data, updated_at) VALUES (?,?,?)",
                         (data["id"], json.dumps(data), data["updated_at"]))
        self._db.commit()
        return data

    def delete(self, list_id: str) -> None:
        self._db.execute("DELETE FROM lists WHERE id = ?", (list_id,))
        self._db.commit()


def normalize(data: dict) -> dict:
    """Fill defaults and drop anything unexpected, so the app can always decode it."""
    now = time.time()
    items = []
    for raw in data.get("items") or []:
        if not isinstance(raw, dict) or not str(raw.get("text", "")).strip():
            continue
        items.append({
            "id": str(raw.get("id") or uuid.uuid4()),
            "text": str(raw["text"]).strip()[:300],
            "done": bool(raw.get("done", False)),
            "added_by": str(raw.get("added_by") or "You")[:40],
            "reason": (str(raw["reason"])[:200] if raw.get("reason") else None),
            "suggested": bool(raw.get("suggested", False)),
            "added_at": float(raw.get("added_at") or now),
        })
    place = data.get("place")
    return {
        "id": str(data.get("id") or uuid.uuid4()),
        "title": str(data.get("title") or "List").strip()[:80],
        "icon": str(data.get("icon") or "checklist")[:60],
        "created_by": str(data.get("created_by") or "You")[:40],
        "place": place if place in PLACES else None,
        "items": items[:500],
        "updated_at": float(data.get("updated_at") or now),
    }


# ---------------- Tools for the assistant ----------------

LIST_TOOLS = [
    {"type": "function", "function": {
        "name": "get_lists",
        "description": "The owner's lists (groceries, projects, packing…) with their items and whether each is done.",
        "parameters": {"type": "object", "properties": {}}}},
    {"type": "function", "function": {
        "name": "create_list",
        "description": "Create a new list. Use place to get a reminder when the owner passes that kind of place: "
                       + ", ".join(PLACES) + ". Pick an SF Symbol icon such as cart.fill, checklist, gift.fill, bag.fill.",
        "parameters": {"type": "object", "properties": {
            "title": {"type": "string"}, "place": {"type": "string", "enum": list(PLACES)},
            "icon": {"type": "string"}, "items": {"type": "array", "items": {"type": "string"}}},
            "required": ["title"]}}},
    {"type": "function", "function": {
        "name": "add_list_items",
        "description": "Add items to a list (by title or id). Set suggested=true when you're guessing the owner needs "
                       "something (e.g. from a camera); suggestions wait for their approval. Give a short reason.",
        "parameters": {"type": "object", "properties": {
            "list": {"type": "string"}, "items": {"type": "array", "items": {"type": "string"}},
            "suggested": {"type": "boolean"}, "reason": {"type": "string"}},
            "required": ["list", "items"]}}},
    {"type": "function", "function": {
        "name": "update_list_items",
        "description": "Tick off (done=true), untick, or remove items on a list, matching item text.",
        "parameters": {"type": "object", "properties": {
            "list": {"type": "string"}, "items": {"type": "array", "items": {"type": "string"}},
            "done": {"type": "boolean"}, "remove": {"type": "boolean"}},
            "required": ["list", "items"]}}},
]


def make_list_tools(store: ListStore) -> dict:
    async def get_lists(_args: dict) -> list[dict]:
        return [{"id": l["id"], "title": l["title"], "place": l["place"],
                 "items": [{"text": i["text"], "done": i["done"], "suggested": i["suggested"]} for i in l["items"]]}
                for l in store.all()]

    async def create_list(args: dict) -> dict:
        title = str(args.get("title") or "").strip()
        if not title:
            return {"error": "title is required"}
        if store.find(title) and store.find(title)["title"].lower() == title.lower():
            return {"error": f"A list called {title} already exists; add to it instead."}
        data = store.put({"title": title, "place": args.get("place"), "icon": args.get("icon"), "created_by": "DAX",
                          "items": [{"text": t, "added_by": "DAX"} for t in args.get("items") or []]})
        return {"status": "created", "id": data["id"], "title": data["title"]}

    async def add_list_items(args: dict) -> dict:
        lst = store.find(str(args.get("list") or ""))
        if lst is None:
            return {"error": "No such list. Use get_lists, or create_list first."}
        existing = {i["text"].lower() for i in lst["items"] if not i["done"]}
        added = []
        for text in args.get("items") or []:
            text = str(text).strip()
            if text and text.lower() not in existing:
                lst["items"].insert(0, {"text": text, "added_by": "DAX", "suggested": bool(args.get("suggested")),
                                        "reason": args.get("reason")})
                added.append(text)
        lst["updated_at"] = time.time()
        store.put(lst)
        return {"status": "added", "list": lst["title"], "added": added,
                "note": "Suggestions wait for the owner's approval." if args.get("suggested") else None}

    async def update_list_items(args: dict) -> dict:
        lst = store.find(str(args.get("list") or ""))
        if lst is None:
            return {"error": "No such list."}
        wanted = {str(t).strip().lower() for t in args.get("items") or []}
        changed = [i["text"] for i in lst["items"] if i["text"].lower() in wanted]
        if args.get("remove"):
            lst["items"] = [i for i in lst["items"] if i["text"].lower() not in wanted]
        else:
            for i in lst["items"]:
                if i["text"].lower() in wanted:
                    i["done"] = bool(args.get("done", True))
                    i["suggested"] = False
        lst["updated_at"] = time.time()
        store.put(lst)
        return {"status": "updated", "list": lst["title"], "items": changed}

    return {"get_lists": get_lists, "create_list": create_list,
            "add_list_items": add_list_items, "update_list_items": update_list_items}
