"""DAX gateway: the single API that DAXMobile talks to."""
from __future__ import annotations

import asyncio
import os
import contextvars
import logging
import secrets
import time
import uuid
from typing import Any, Optional

from fastapi import Depends, FastAPI, Header, HTTPException, Request, Response
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from pydantic import BaseModel, Field

from . import config
from .accounts import EMERGENCY_SIGNOUT, MANAGE_PEOPLE, OWNER_ID, Accounts, allows, is_owner, public_user, within_schedule
from .activity import ActivityLog, Presence
from .backups import Backups
from .sentry import Sentry
from .errands import ERRAND_TOOLS, PLACE_NAMES, Errands, decision_prompt, make_errand_tools, parse_decision
from .alerts import AlertStore
from .extras import DashboardFeeds, FrigateClient, Inbox, load_links
from .lists import LIST_TOOLS, ListStore, make_list_tools
from .assistant import HOME_TOOLS, TOOLS, Assistant
from .homeassistant import ACTIONS, SENSITIVE, HomeAssistantClient, describe
from .infra import KumaClient, ProxmoxClient

VERSION = "0.7.0"

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
log = logging.getLogger("dax")

settings = config.load()
proxmox = ProxmoxClient(settings)
kuma = KumaClient(settings)
alerts = AlertStore(settings)
home = HomeAssistantClient(settings)
inbox = Inbox(settings)
feeds = DashboardFeeds(settings)
frigate = FrigateClient(settings)
list_store = ListStore(settings)
accounts = Accounts(settings)
current_user: contextvars.ContextVar[dict] = contextvars.ContextVar("current_user")
current_device: contextvars.ContextVar[str] = contextvars.ContextVar("current_device", default="")
acting_via: contextvars.ContextVar[str] = contextvars.ContextVar("acting_via", default="app")
activity = ActivityLog(settings)
presence = Presence(settings)


def _name(user: dict) -> str:
    return (f"{user.get('first_name', '')} {user.get('last_name', '')}".strip()
            or ("Owner" if user.get("role") == "owner" else "Someone"))


def audit(action: str, target: str, detail: str | None = None, user: dict | None = None) -> None:
    """Record who did what. Requests from Ask DAX are marked as done via DAX."""
    user = user or current_user.get(None) or {"id": None, "first_name": "System"}
    activity.add(user.get("id"), _name(user), action, target, detail, acting_via.get())

# Device changes requested by Ask DAX wait here until the owner confirms them in the app.
PENDING_TTL = 300
pending_actions: dict[str, dict] = {}
_chat_pending: contextvars.ContextVar[list] = contextvars.ContextVar("chat_pending")

app = FastAPI(title="DAX gateway", version=VERSION, docs_url=None, redoc_url=None)
bearer = HTTPBearer(auto_error=False)


async def require_token(creds: Optional[HTTPAuthorizationCredentials] = Depends(bearer)) -> dict:
    """Every API call: who is this? The owner uses DAX_API_TOKEN; everyone else a device token."""
    user = accounts.authenticate(creds.credentials) if creds else None
    if user is None:
        raise HTTPException(status_code=401, detail="invalid token")
    current_user.set(user)
    current_device.set("master" if accounts.is_master(creds.credentials) else accounts.device_id(creds.credentials))
    return user


def me() -> dict:
    return current_user.get({"id": OWNER_ID, "role": "owner"})


def need(resource: str) -> None:
    if not allows(me(), resource):
        raise HTTPException(status_code=403, detail="You don't have access to this.")


def require_owner() -> None:
    if not is_owner(me()):
        raise HTTPException(status_code=403, detail="Only the owner can do this.")


def can_manage_people(user: dict) -> bool:
    """The owner, and admins the owner has given 'Manage people'."""
    return is_owner(user) or (user.get("role") == "admin" and bool(user.get("permissions", {}).get(MANAGE_PEOPLE)))


def require_people_manager(target_id: str | None = None) -> None:
    """People managers may look after members, guests and custom roles. Only the owner manages admins."""
    user = me()
    if not can_manage_people(user):
        raise HTTPException(status_code=403, detail="You can't manage people.")
    if target_id and not is_owner(user):
        target = accounts.get(target_id)
        if target and target.get("role") in ("owner", "admin") and target_id != user["id"]:
            raise HTTPException(status_code=403, detail="Only the owner can change admins.")


async def home_area_ids() -> dict[str, str]:
    """Area name -> area id, for permission checks on rooms."""
    try:
        return {a["name"]: a["id"] for a in await home._areas()}
    except Exception:
        return {}


def entity_allowed(user: dict, entity: dict, area_ids: dict[str, str]) -> bool:
    """Doors, locks and covers need their own switch; everything else follows its room."""
    if user.get("role") in ("owner", "admin"):
        return True
    if entity["domain"] in ("lock", "cover"):      # doors have their own switch, even without app.house
        return allows(user, f"entity.{entity['entity_id']}")
    if not allows(user, "app.house"):
        return False
    area = entity.get("area")
    if area is None:
        return False
    return allows(user, f"area.{area_ids.get(area, area)}")


# ---------- data helpers (also used as LLM tools) ----------

async def _safe(coro, errors: list[str], label: str, default):
    try:
        return await coro
    except Exception as exc:
        log.warning("%s failed: %s", label, exc)
        errors.append(f"{label}: {exc.__class__.__name__}")
        return default


async def build_summary() -> dict:
    errors: list[str] = []
    nodes, guests, monitors = await asyncio.gather(
        _safe(proxmox.nodes(), errors, "proxmox nodes", []),
        _safe(proxmox.guests(), errors, "proxmox guests", []),
        _safe(kuma.monitors(), errors, "uptime kuma", []),
    )
    return {
        "nodes_online": sum(1 for n in nodes if n["status"] == "online"),
        "nodes_total": len(nodes),
        "guests_running": sum(1 for g in guests if g["status"] == "running"),
        "guests_total": len(guests),
        "monitors_up": sum(1 for m in monitors if m["status"] == "up"),
        "monitors_total": len(monitors),
        "active_alerts": alerts.active_count(),
        "errors": errors,
    }


def _systems_tool(fn):
    async def wrapped(args: dict):
        if not allows(me(), "app.systems"):
            return {"error": "This person doesn't have access to servers or services."}
        return await fn(args)
    return wrapped


async def tool_guests(args: dict) -> list[dict]:
    guests = await proxmox.guests()
    status = args.get("status", "any")
    return [g for g in guests if status in (None, "any") or g["status"] == status]


async def tool_monitors(args: dict) -> list[dict]:
    monitors = await kuma.monitors()
    if args.get("only_problems"):
        monitors = [m for m in monitors if m["status"] != "up"]
    return monitors


async def tool_alerts(args: dict) -> list[dict]:
    return alerts.list(include_acknowledged=bool(args.get("include_acknowledged")), limit=30)


async def tool_home_devices(args: dict) -> list[dict]:
    data = await home.home()
    entities = data["entities"]
    if args.get("area"):
        wanted = str(args["area"]).lower()
        entities = [e for e in entities if (e["area"] or "").lower() == wanted]
    if args.get("domain"):
        entities = [e for e in entities if e["domain"] == args["domain"]]
    user = me()
    area_ids = {a["name"]: a["id"] for a in data["areas"]}
    entities = [e for e in entities if entity_allowed(user, e, area_ids)]
    keys = ("entity_id", "name", "state", "area", "device_class", "unit", "brightness_pct",
            "current_temperature", "target_temperature")
    return [{k: e[k] for k in keys if e.get(k) is not None} for e in entities]


async def tool_control_home(args: dict) -> dict:
    entity_id = str(args.get("entity_id", ""))
    action = str(args.get("action", ""))
    value = args.get("value")
    domain = entity_id.split(".", 1)[0]
    if action not in ACTIONS.get(domain, {}):
        return {"error": f"'{action}' isn't allowed for {domain}. Allowed: {sorted(ACTIONS.get(domain, {}))}"}
    entity = await home.state(entity_id)
    if entity is None:
        return {"error": f"No entity called {entity_id}. Use list_home_devices to find it."}
    if not entity_allowed(me(), entity, await home_area_ids()):
        return {"error": "This person isn't allowed to control that device."}
    pending = create_pending(entity_id, action, value, entity)
    try:
        _chat_pending.get().append(pending)
    except LookupError:
        pass
    return {"status": "awaiting_owner_confirmation", "description": pending["description"]}


def create_pending(entity_id: str, action: str, value: Any, entity: dict | None) -> dict:
    now = time.time()
    for key in [k for k, v in pending_actions.items() if v["expires_at"] < now]:
        del pending_actions[key]
    domain = entity_id.split(".", 1)[0]
    item = {
        "id": uuid.uuid4().hex[:12],
        "entity_id": entity_id,
        "action": action,
        "value": float(value) if isinstance(value, (int, float)) else None,
        "description": describe(entity, entity_id, action, value if isinstance(value, (int, float)) else None),
        "requires_biometrics": (domain, action) in SENSITIVE,
        "expires_at": now + PENDING_TTL,
        "user_id": me()["id"],
    }
    pending_actions[item["id"]] = item
    return item


async def tool_send_to_phone(args: dict) -> dict:
    title = str(args.get("title") or "Message from DAX")[:120]
    body = str(args.get("body") or "")
    sensitive = bool(args.get("sensitive"))
    kind = args.get("kind") if args.get("kind") in ("message", "project", "briefing", "security") else "message"
    item = inbox.add(title, body, kind=kind, sensitive=sensitive, user_id=me()["id"])
    # Sensitive content never goes through ntfy: the push only says something arrived.
    await alerts.push(title if not sensitive else "DAX sent you something sensitive",
                      "Open DAXMobile to read it." if sensitive else body[:180], "info")
    return {"status": "sent", "id": item["id"]}


async def tool_camera_detections(args: dict) -> list[dict]:
    if not allows(me(), "app.cameras"):
        return [{"error": "This person doesn't have access to cameras."}]
    events = [e for e in await frigate.events(limit=int(args.get("limit") or 20)) if allows(me(), f"camera.{e['camera']}")]
    if args.get("camera"):
        events = [e for e in events if e["camera"] == args["camera"]]
    return events


SEND_TOOLS = [
    {
        "type": "function",
        "function": {
            "name": "send_to_phone",
            "description": "Send something to the owner's DAXMobile Inbox: a note, a summary, a project update or "
                           "anything they asked you to send. Mark passwords, codes, personal or financial details "
                           "as sensitive; they are hidden behind Face ID and never sent in a push notification.",
            "parameters": {
                "type": "object",
                "properties": {
                    "title": {"type": "string"},
                    "body": {"type": "string", "description": "Markdown"},
                    "kind": {"type": "string", "enum": ["message", "project", "security"]},
                    "sensitive": {"type": "boolean"},
                },
                "required": ["title", "body"],
            },
        },
    },
]

CAMERA_TOOLS = [
    {
        "type": "function",
        "function": {
            "name": "list_camera_detections",
            "description": "Recent Frigate detections (person, car, package…) with camera name and Unix time.",
            "parameters": {
                "type": "object",
                "properties": {"camera": {"type": "string"}, "limit": {"type": "integer"}},
            },
        },
    },
]

async def _summary_tool(_a: dict) -> dict:
    return await build_summary()


async def _nodes_tool(_a: dict) -> list[dict]:
    return await proxmox.nodes()


tools = {
    "get_infrastructure_summary": _systems_tool(_summary_tool),
    "list_proxmox_nodes": _systems_tool(_nodes_tool),
    "list_proxmox_guests": _systems_tool(tool_guests),
    "list_service_monitors": _systems_tool(tool_monitors),
    "list_alerts": _systems_tool(tool_alerts),
}
specs = list(TOOLS) + SEND_TOOLS + LIST_TOOLS
tools["send_to_phone"] = tool_send_to_phone
def _lists_tool(fn):
    async def wrapped(args: dict):
        if not allows(me(), "app.lists"):
            return {"error": "This person doesn't have access to lists."}
        return await fn(args)
    return wrapped


tools.update({name: _lists_tool(fn) for name, fn in make_list_tools(list_store, lambda: me()["id"]).items()})
errands = Errands(settings)
tools.update(make_errand_tools(errands, lambda: me()["id"]))
specs += ERRAND_TOOLS
backups = Backups(settings.data_dir, settings.backup_dir, settings.backup_keep)
sentry = Sentry(settings)
if frigate.enabled:
    tools["list_camera_detections"] = tool_camera_detections
    specs += CAMERA_TOOLS
if home.enabled:
    tools.update({"list_home_devices": tool_home_devices, "control_home_device": tool_control_home})
    specs += HOME_TOOLS
assistant = Assistant(settings, tools, specs)


# ---------- API ----------

@app.get("/api/health", dependencies=[Depends(require_token)])
async def health() -> dict:
    llm_ok, pve_ok, kuma_ok, ha_ok = await asyncio.gather(
        assistant.ping(), _reachable(proxmox.nodes()), _reachable(kuma.monitors()), _reachable(home.ping()))
    return {"status": "ok", "version": VERSION, "llm": llm_ok,
            "proxmox": pve_ok and proxmox.enabled, "kuma": kuma_ok and kuma.enabled,
            "home_assistant": ha_ok and home.enabled}


async def _reachable(coro) -> bool:
    try:
        result = await coro
        return result is not False
    except Exception:
        return False


@app.get("/api/summary", dependencies=[Depends(require_token)])
async def summary() -> dict:
    need("app.systems")
    return await build_summary()


@app.get("/api/nodes", dependencies=[Depends(require_token)])
async def nodes() -> dict:
    need("app.systems")
    try:
        n, g = await asyncio.gather(proxmox.nodes(), proxmox.guests())
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"Proxmox unreachable: {exc.__class__.__name__}")
    return {"nodes": n, "guests": g}


@app.get("/api/monitors", dependencies=[Depends(require_token)])
async def monitors() -> dict:
    need("app.systems")
    try:
        return {"monitors": await kuma.monitors()}
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"Uptime Kuma unreachable: {exc.__class__.__name__}")


@app.get("/api/alerts", dependencies=[Depends(require_token)])
async def list_alerts() -> dict:
    need("app.systems")
    return {"alerts": alerts.list()}


@app.post("/api/alerts/{alert_id}/unack", dependencies=[Depends(require_token)])
async def unack_alert(alert_id: str) -> dict:
    """Reopen an alert that was acknowledged earlier."""
    need("app.systems")
    if not alerts.unacknowledge(alert_id):
        raise HTTPException(status_code=404, detail="no such alert")
    audit("Reopened alert", alert_id)
    return {"ok": True}


@app.post("/api/alerts/{alert_id}/ack", dependencies=[Depends(require_token)])
async def ack_alert(alert_id: str) -> dict:
    need("app.systems")
    if not alerts.acknowledge(alert_id):
        raise HTTPException(status_code=404, detail="no such alert")
    audit("Acknowledged alert", alert_id)
    return {"ok": True}


class ChatMessageIn(BaseModel):
    role: str
    content: str = Field(max_length=20000)


class ChatIn(BaseModel):
    messages: list[ChatMessageIn] = Field(min_length=1, max_length=40)
    context: dict[str, Any] = {}


@app.post("/api/chat", dependencies=[Depends(require_token)])
async def chat(body: ChatIn) -> dict:
    need("app.askdax")
    collected: list[dict] = []
    _chat_pending.set(collected)
    acting_via.set("DAX")
    user = me()
    body.context["speaker"] = f"{user.get('first_name', '')} {user.get('last_name', '')}".strip()
    body.context["speaker_is_owner"] = is_owner(user)
    try:
        reply, used = await assistant.chat([m.model_dump() for m in body.messages], body.context)
    except Exception as exc:
        log.exception("chat failed")
        raise HTTPException(status_code=502, detail=f"Language model error: {exc.__class__.__name__}")
    return {"reply": reply, "tools_used": used, "pending_actions": [_public(p) for p in collected]}


def _public(item: dict) -> dict:
    return {k: item[k] for k in ("id", "entity_id", "action", "value", "description", "requires_biometrics")}


# ---------- Home Assistant ----------

def _require_home() -> None:
    if not home.enabled:
        raise HTTPException(status_code=404, detail="Home Assistant is not configured (HA_URL, HA_TOKEN)")


@app.get("/api/home", dependencies=[Depends(require_token)])
async def home_state() -> dict:
    _require_home()
    user = me()
    if not allows(user, "app.house") and not any(k.startswith("entity.") and v for k, v in user.get("permissions", {}).items()):
        raise HTTPException(status_code=403, detail="You don't have access to this.")
    try:
        data = await home.home()
        user = me()
        if user.get("role") in ("owner", "admin"):
            return data
        area_ids = {a["name"]: a["id"] for a in data["areas"]}
        entities = [e for e in data["entities"] if entity_allowed(user, e, area_ids)]
        used = {e["area"] for e in entities}
        return {"areas": [a for a in data["areas"] if a["name"] in used], "entities": entities}
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"Home Assistant unreachable: {exc.__class__.__name__}")


class HomeActionIn(BaseModel):
    entity_id: str = Field(pattern=r"^[a-z_]+\.[a-z0-9_]+$")
    action: str
    value: Optional[float] = None


@app.post("/api/home/action", dependencies=[Depends(require_token)])
async def home_action(body: HomeActionIn) -> dict:
    """A direct tap in the app. Sensitive actions are gated by Face ID in the app itself."""
    _require_home()
    return await _perform(body.entity_id, body.action, body.value)


async def check_entity_access(entity_id: str) -> None:
    user = me()
    if user.get("role") in ("owner", "admin"):
        return
    entity = await home.state(entity_id)
    if entity is None or not entity_allowed(user, entity, await home_area_ids()):
        raise HTTPException(status_code=403, detail="You don't have access to this device.")
    if entity["domain"] in ("lock", "cover") and not within_schedule(user):
        raise HTTPException(status_code=403, detail="Your access to doors is outside your schedule right now.")


@app.post("/api/actions/{action_id}/confirm", dependencies=[Depends(require_token)])
async def confirm_action(action_id: str) -> dict:
    item = pending_actions.get(action_id)
    if item is None or item["expires_at"] < time.time() or item.get("user_id") != me()["id"]:
        pending_actions.pop(action_id, None)
        raise HTTPException(status_code=410, detail="That request has expired. Ask again.")
    pending_actions.pop(action_id, None)
    acting_via.set("DAX, confirmed")
    return await _perform(item["entity_id"], item["action"], item["value"])


@app.post("/api/actions/{action_id}/cancel", dependencies=[Depends(require_token)])
async def cancel_action(action_id: str) -> dict:
    pending_actions.pop(action_id, None)
    return {"ok": True}


async def _perform(entity_id: str, action: str, value: Optional[float]) -> dict:
    await check_entity_access(entity_id)
    try:
        entity = await home.perform(entity_id, action, value)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    except Exception as exc:
        log.exception("home action failed")
        raise HTTPException(status_code=502, detail=f"Home Assistant error: {exc.__class__.__name__}")
    log.info("home action %s %s %s", action, entity_id, value if value is not None else "")
    from .homeassistant import describe as _describe
    audit(_describe(entity, entity_id, action, value), entity.get("name", entity_id) if entity else entity_id)
    return {"ok": True, "entity": entity}


# ---------- Inbox ----------

class InboxIn(BaseModel):
    title: str = Field(min_length=1, max_length=200)
    body: str = Field(default="", max_length=50000)
    kind: str = "message"
    sensitive: bool = False
    source: str = "DAX"
    link: Optional[str] = None
    attachment_name: Optional[str] = None
    notify: bool = True
    user_id: Optional[str] = None      # owner only: send to someone else's Inbox


@app.get("/api/inbox", dependencies=[Depends(require_token)])
async def list_inbox() -> dict:
    return {"items": inbox.list(user_id=me()["id"])}


@app.post("/api/inbox", dependencies=[Depends(require_token)])
async def add_inbox(body: InboxIn) -> dict:
    """For DAX, scripts and automations on your server: put something in the owner's Inbox."""
    target = body.user_id or me()["id"]
    if target != me()["id"]:
        require_owner()
        if accounts.get(target) is None:
            raise HTTPException(status_code=404, detail="no such person")
    item = inbox.add(body.title, body.body, kind=body.kind, sensitive=body.sensitive, source=body.source,
                     link=body.link, attachment_name=body.attachment_name, user_id=target)
    if body.notify:
        await alerts.push(body.title if not body.sensitive else "DAX sent you something sensitive",
                          "Open DAXMobile to read it." if body.sensitive else body.body[:180], "info")
    return item


@app.post("/api/inbox/{item_id}/read", dependencies=[Depends(require_token)])
async def inbox_read(item_id: str) -> dict:
    if not inbox.set_read(item_id, True, user_id=me()["id"]):
        raise HTTPException(status_code=404, detail="no such item")
    return {"ok": True}


@app.post("/api/inbox/{item_id}/unread", dependencies=[Depends(require_token)])
async def inbox_unread(item_id: str) -> dict:
    if not inbox.set_read(item_id, False, user_id=me()["id"]):
        raise HTTPException(status_code=404, detail="no such item")
    return {"ok": True}


@app.delete("/api/inbox/{item_id}", dependencies=[Depends(require_token)])
async def inbox_delete(item_id: str) -> dict:
    inbox.delete(item_id, user_id=me()["id"])
    return {"ok": True}


# ---------- People & sign-in ----------

@app.get("/api/me", dependencies=[Depends(require_token)])
async def get_me() -> dict:
    user = me()
    return {"user": public_user(user), "is_owner": is_owner(user), "within_schedule": within_schedule(user),
            "can_manage_people": can_manage_people(user), "using_master_key": current_device.get() == "master",
            "can_emergency_signout": user.get("role") == "admin" and bool(user.get("permissions", {}).get(EMERGENCY_SIGNOUT))}


class OwnerDeviceIn(BaseModel):
    device_name: str = Field(default="iPhone", max_length=80)


@app.post("/api/auth/owner-device", dependencies=[Depends(require_token)])
async def owner_device(body: OwnerDeviceIn) -> dict:
    """Swap the master key for a device key. The app does this straight after pairing, so the
    master key is never kept on a phone and every owner device can be signed out on its own."""
    if current_device.get() != "master":
        raise HTTPException(status_code=403, detail="Use the master key for this.")
    token = accounts.issue_device(OWNER_ID, body.device_name)
    audit("Paired an owner device", body.device_name)
    await alerts.push("New owner device", f"{body.device_name} was paired as the owner. If this wasn't you, "
                      "change DAX_API_TOKEN on the server now.", "warning")
    return {"token": token}


class RedeemIn(BaseModel):
    code: str = Field(min_length=6, max_length=40)
    device_name: str = Field(default="iPhone", max_length=80)


@app.post("/api/auth/redeem")
async def redeem(body: RedeemIn) -> dict:
    """First sign-in on a new phone: trade a one-time invite code for this phone's own token."""
    result = accounts.redeem(body.code, body.device_name)
    if result is None:
        await asyncio.sleep(1.5)          # slow down guessing
        raise HTTPException(status_code=401, detail="That invite code is wrong, used or expired.")
    token, user = result
    log.info("invite redeemed for %s %s on %s", user["first_name"], user["last_name"], body.device_name)
    audit("Signed in on a new device", body.device_name, user=user)
    return {"token": token, "user": public_user(user)}


@app.get("/api/users", dependencies=[Depends(require_token)])
async def list_users() -> dict:
    require_people_manager()
    return {"users": [public_user(u) for u in accounts.all()]}


@app.put("/api/users/{user_id}", dependencies=[Depends(require_token)])
async def save_user(user_id: str, request: Request) -> dict:
    require_people_manager(user_id)
    data = await request.json()
    if not isinstance(data, dict):
        raise HTTPException(status_code=400, detail="expected a person")
    data["id"] = user_id
    existing = accounts.get(user_id) or {}
    if "deletion" not in data:
        data["deletion"] = existing.get("deletion")
    if not is_owner(me()):
        # Managers can't make admins or hand out "Manage people", and can't change their own access.
        if user_id == me()["id"]:
            raise HTTPException(status_code=403, detail="Ask the owner to change your own access.")
        if data.get("role") in ("owner", "admin"):
            raise HTTPException(status_code=403, detail="Only the owner can make someone an admin.")
        perms = data.get("permissions") if isinstance(data.get("permissions"), dict) else {}
        perms[MANAGE_PEOPLE] = bool(existing.get("permissions", {}).get(MANAGE_PEOPLE))
        perms[EMERGENCY_SIGNOUT] = bool(existing.get("permissions", {}).get(EMERGENCY_SIGNOUT))
        data["permissions"] = perms
        data["deletion"] = existing.get("deletion")
    saved = accounts.save(data)
    audit("Updated access for", _name(saved))
    return public_user(saved)


@app.delete("/api/users/{user_id}", dependencies=[Depends(require_token)])
async def delete_user(user_id: str) -> dict:
    """Removing someone ends their access now. Their data is kept for 180 days (or longer on hold)."""
    require_people_manager(user_id)
    if user_id == me()["id"]:
        raise HTTPException(status_code=400, detail="Use 'Delete my data' to leave.")
    person = accounts.get(user_id)
    if person is None:
        raise HTTPException(status_code=404, detail="No such person.")
    if is_owner(person):
        raise HTTPException(status_code=400, detail="The owner can't be removed.")
    person["active"] = False
    person["deletion"] = person.get("deletion") or {"requested_at": time.time()}
    accounts.save(person)
    accounts.revoke_devices(user_id)
    audit("Removed", _name(person))
    return {"ok": True}


@app.post("/api/users/{user_id}/invite", dependencies=[Depends(require_token)])
async def invite_user(user_id: str) -> dict:
    require_people_manager(user_id)
    try:
        invite = accounts.create_invite(user_id)
    except ValueError as exc:
        raise HTTPException(status_code=404, detail=str(exc))
    audit("Created an invite for", _name(accounts.get(user_id) or {}))
    return invite


@app.post("/api/users/{user_id}/signout", dependencies=[Depends(require_token)])
async def sign_out_user(user_id: str) -> dict:
    """Sign the person out on every device (they'll need a new invite)."""
    require_people_manager(user_id)
    removed = accounts.revoke_devices(user_id)
    audit("Signed out everywhere", _name(accounts.get(user_id) or {}))
    return {"devices_removed": removed}


# ---------- DAX Sentry: unknown USB devices and network links ----------

_CONSOLE = os.path.join(os.path.dirname(__file__), "console.html")


@app.get("/console", include_in_schema=False)
async def sentry_console() -> Response:
    """A small page for approving or denying devices from a laptop browser (signs in with a device key)."""
    with open(_CONSOLE, encoding="utf-8") as fh:
        return Response(fh.read(), media_type="text/html", headers={
            "Content-Security-Policy": "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; "
                                       "connect-src 'self'; frame-ancestors 'none'",
            "Cache-Control": "no-store", "Referrer-Policy": "no-referrer"})

def require_admin() -> None:
    if me().get("role") not in ("owner", "admin"):
        raise HTTPException(status_code=403, detail="Only the owner or an admin can do this.")


class SentryDevice(BaseModel):
    kind: str = Field(pattern="^(usb|net)$")
    id: str = Field(min_length=1, max_length=200)
    description: str = Field(default="", max_length=200)


class SentryEvent(SentryDevice):
    action: str = Field(pattern="^(added|removed|link_up|link_down)$")


class SentryReport(BaseModel):
    platform: Optional[str] = Field(default=None, max_length=40)
    inventory: Optional[list[SentryDevice]] = Field(default=None, max_length=500)
    events: list[SentryEvent] = Field(default_factory=list, max_length=200)


async def _sentry_unknown(machine: dict, kind: str, device_id: str, description: str, action: str) -> None:
    sentry.record(machine["id"], kind, action, device_id, description, trusted=False)
    what = "USB device" if kind == "usb" else "network connection"
    denied = sentry.decision(machine["id"], device_id) == "deny"
    title = f"{'Denied' if denied else 'Unknown'} {what} on {machine['name']}"
    await alerts.raise_alert("critical", title, f"{description or device_id}. If this wasn't you, check "
                             f"{machine['name']} now. You can trust it in Systems › Sentry.", "DAX Sentry",
                             dedupe_key=f"sentry:{machine['id']}:{device_id}")
    activity.add(None, "DAX Sentry", "Spotted an unknown " + what + " on", machine["name"], description, "Sentry")


@app.post("/api/sentry/report")
async def sentry_report(body: SentryReport, x_sentry_key: Optional[str] = Header(default=None)) -> dict:
    """Agents report here with their own key (X-Sentry-Key): an inventory on start and every
    minute (also the heartbeat), and events as they happen."""
    machine = sentry.machine_for_key(x_sentry_key or "")
    if machine is None:
        raise HTTPException(status_code=401, detail="unknown sentry key")
    if sentry.seen(machine["id"], body.platform):
        alerts.resolve(f"sentry-silent:{machine['id']}")
        await alerts.raise_alert("info", f"Sentry on {machine['name']} is reporting again", "", "DAX Sentry")

    if body.inventory is not None and machine["learning"]:
        for d in body.inventory:
            if sentry.decision(machine["id"], d.id) is None:      # learning never overrides a deny
                sentry.trust(machine["id"], d.id, d.kind, d.description)
        sentry.set_learning(machine["id"], False)
        activity.add(None, "DAX Sentry", f"Learned {len(body.inventory)} devices on", machine["name"], None, "Sentry")
        # Carry on: anything denied that was plugged in during learning still alerts below.

    flagged = {(e["machine_id"], e["device_id"]) for e in sentry.unknown_present(include_denied=True)}
    for event in body.events:
        trusted = sentry.is_trusted(machine["id"], event.id)
        if event.action in ("added", "link_up") and not trusted:
            await _sentry_unknown(machine, event.kind, event.id, event.description, event.action)
            flagged.add((machine["id"], event.id))
        else:
            sentry.record(machine["id"], event.kind, event.action, event.id, event.description, trusted)
            if not trusted and event.action in ("removed", "link_down"):
                flagged.discard((machine["id"], event.id))
                await alerts.push(f"Unknown device removed from {machine['name']}", event.description or event.id)
    # Anything untrusted that's present but was never reported (e.g. plugged in while the agent was down).
    for d in body.inventory or []:
        if (machine["id"], d.id) not in flagged and not sentry.is_trusted(machine["id"], d.id):
            await _sentry_unknown(machine, d.kind, d.id, d.description, "added" if d.kind == "usb" else "link_up")
    present = [(e.kind, e.id) for e in body.events if e.action == "added"] + [(d.kind, d.id) for d in body.inventory or []]
    current = sentry.machine(machine["id"]) or machine
    return {"ok": True, "block": sentry.to_block(machine["id"], present),
            "allow": sentry.to_allow(machine["id"], present), "enforce": bool(current["enforce"])}


@app.get("/api/sentry", dependencies=[Depends(require_token)])
async def sentry_overview() -> dict:
    require_admin()
    names = {m["id"]: m["name"] for m in sentry.machines()}
    events = [e | {"machine": names.get(e["machine_id"], "?")} for e in sentry.events(60)]
    unknown = [e | {"machine": names.get(e["machine_id"], "?")} for e in sentry.unknown_present()]
    return {"machines": sentry.machines(), "unknown": unknown, "events": events}


class EnrollIn(BaseModel):
    name: str = Field(min_length=1, max_length=60)


@app.post("/api/sentry/machines", dependencies=[Depends(require_token)])
async def sentry_enroll(body: EnrollIn) -> dict:
    require_owner()
    machine, key = sentry.enroll(body.name)
    audit("Added a Sentry machine", machine["name"])
    return {"machine": machine, "key": key}


@app.delete("/api/sentry/machines/{machine_id}", dependencies=[Depends(require_token)])
async def sentry_remove(machine_id: str) -> dict:
    require_owner()
    machine = sentry.machine(machine_id)
    if not machine or not sentry.remove(machine_id):
        raise HTTPException(status_code=404, detail="No such machine.")
    audit("Removed a Sentry machine", machine["name"])
    return {"ok": True}


class LearnIn(BaseModel):
    learning: bool


@app.post("/api/sentry/machines/{machine_id}/learn", dependencies=[Depends(require_token)])
async def sentry_learn(machine_id: str, body: LearnIn) -> dict:
    """Learning mode trusts everything connected at the machine's next report (e.g. after new hardware)."""
    require_owner()
    machine = sentry.machine(machine_id)
    if not machine:
        raise HTTPException(status_code=404, detail="No such machine.")
    sentry.set_learning(machine_id, body.learning)
    audit("Turned on Sentry learning for" if body.learning else "Turned off Sentry learning for", machine["name"])
    return sentry.machine(machine_id)


@app.post("/api/sentry/machines/{machine_id}/enforce", dependencies=[Depends(require_token)])
async def sentry_enforce(machine_id: str, body: LearnIn) -> dict:
    """Blocking (on by default): USB devices stay switched off until approved; denied ones always stay off."""
    require_owner()
    machine = sentry.machine(machine_id)
    if not machine:
        raise HTTPException(status_code=404, detail="No such machine.")
    sentry.set_enforce(machine_id, body.learning)
    audit("Turned on USB blocking for" if body.learning else "Turned off USB blocking for", machine["name"])
    return sentry.machine(machine_id)


@app.get("/api/sentry/devices", dependencies=[Depends(require_token)])
async def sentry_devices() -> dict:
    """The device database: every approved and denied device."""
    require_admin()
    names = {m["id"]: m["name"] for m in sentry.machines()} | {Sentry.ANY: "All machines"}
    return {"devices": [d | {"machine": names.get(d["machine_id"], "?")} for d in sentry.database()]}


class DecisionIn(BaseModel):
    machine_id: str                     # a machine id, or "*" for every machine
    device_id: str = Field(min_length=1, max_length=200)
    kind: str = Field(pattern="^(usb|net)$")
    decision: str = Field(pattern="^(allow|deny)$")
    description: Optional[str] = Field(default=None, max_length=200)
    note: Optional[str] = Field(default=None, max_length=200)


@app.post("/api/sentry/devices", dependencies=[Depends(require_token)])
async def sentry_decide(body: DecisionIn) -> dict:
    """Approve or deny a device, on one machine or on all of them."""
    require_owner()
    if body.machine_id != Sentry.ANY and not sentry.machine(body.machine_id):
        raise HTTPException(status_code=404, detail="No such machine.")
    sentry.decide(body.machine_id, body.device_id, body.kind, body.description, body.decision, body.note)
    # Either answer settles the alert; a denied device alerts again if it's plugged in again.
    for m in (sentry.machines() if body.machine_id == Sentry.ANY else [{"id": body.machine_id}]):
        alerts.resolve(f"sentry:{m['id']}:{body.device_id}")
    where = "all machines" if body.machine_id == Sentry.ANY else sentry.machine(body.machine_id)["name"]
    audit(("Approved" if body.decision == "allow" else "Denied") + " a device on", where, body.description)
    return {"ok": True}


@app.delete("/api/sentry/devices/{machine_id}/{device_id:path}", dependencies=[Depends(require_token)])
async def sentry_forget(machine_id: str, device_id: str) -> dict:
    """Remove a decision; the device counts as unknown again."""
    require_owner()
    if not sentry.forget(machine_id, device_id):
        raise HTTPException(status_code=404, detail="No decision for that device.")
    audit("Removed a device decision", device_id)
    return {"ok": True}


async def _sentry_watch_loop() -> None:
    while True:
        await asyncio.sleep(60)
        for machine in sentry.newly_silent():
            await alerts.raise_alert("critical", f"Sentry on {machine['name']} stopped reporting",
                                     "The machine may be off, offline, or someone stopped its Sentry agent.",
                                     "DAX Sentry", dedupe_key=f"sentry-silent:{machine['id']}")


# ---------- Signed-in devices ----------

def _device_view(d: dict, names: dict[str, str]) -> dict:
    return d | {"person": names.get(d["user_id"], "Someone"), "this_device": d["id"] == current_device.get()}


@app.get("/api/devices", dependencies=[Depends(require_token)])
async def list_devices() -> dict:
    """People managers see every signed-in phone; everyone else sees their own.
    The owner's master token (used to pair the owner's own phone) isn't a device and isn't listed."""
    user = me()
    names = {u["id"]: _name(u) for u in accounts.all()}
    names[OWNER_ID] = "Owner"
    if can_manage_people(user):
        devices = accounts.devices()
        if not is_owner(user) and not user.get("permissions", {}).get(EMERGENCY_SIGNOUT):
            devices = [d for d in devices if d["user_id"] != OWNER_ID]
    else:
        devices = accounts.devices(user["id"])
        if user.get("role") == "admin" and user.get("permissions", {}).get(EMERGENCY_SIGNOUT):
            devices += accounts.devices(OWNER_ID)
    return {"devices": [_device_view(d, names) for d in devices]}


@app.delete("/api/devices/{device_id}", dependencies=[Depends(require_token)])
async def revoke_device(device_id: str) -> dict:
    """Sign out one phone. Anyone can sign out their own; managers can sign out others they manage."""
    owner_id = accounts.device_owner(device_id)
    if owner_id is None:
        raise HTTPException(status_code=404, detail="No such device.")
    user = me()
    emergency = (owner_id == OWNER_ID and not is_owner(user) and user.get("role") == "admin"
                 and bool(user.get("permissions", {}).get(EMERGENCY_SIGNOUT)))
    if owner_id != user["id"] and not emergency:
        require_people_manager(owner_id)
    accounts.revoke_device(device_id)
    if emergency:
        audit("Emergency: signed out an owner device", device_id)
        await alerts.raise_alert("critical", "Owner device signed out",
                                 f"{_name(user)} signed out one of your devices in an emergency.", "DAX gateway")
    else:
        audit("Signed out a device of", _name(accounts.get(owner_id) or {}))
    return {"ok": True}


# ---------- Places: DAX decides whether passing a store is worth a notification ----------

class NearbyIn(BaseModel):
    place: str
    name: str = Field(default="", max_length=120)
    speed: Optional[float] = None        # m/s, if the phone knows


@app.get("/api/places/watch", dependencies=[Depends(require_token)])
async def places_to_watch() -> dict:
    """Kinds of places this person's phone should notice: open errands DAX noted, plus lists that need a place."""
    user = me()
    kinds = {e["place"] for e in errands.open(user["id"])}
    if allows(user, "app.lists"):
        kinds |= {l["place"] for l in list_store.all(user_id=user["id"])
                  if l.get("place") and any(not i.get("done") and not i.get("suggested") for i in l.get("items", []))}
    return {"places": sorted(kinds)}


@app.post("/api/places/nearby", dependencies=[Depends(require_token)])
async def passing_place(body: NearbyIn) -> dict:
    """The phone is passing a kind of place. DAX decides whether to say anything."""
    user = me()
    if body.place not in PLACE_NAMES:
        raise HTTPException(status_code=400, detail="unknown place")
    quiet = {"notify": False, "title": "", "body": ""}
    if errands.recently_nudged(user["id"], body.place):
        return quiet
    open_errands = errands.open(user["id"], body.place)
    items: dict[str, list[str]] = {}
    if allows(user, "app.lists"):
        for l in list_store.all(user_id=user["id"]):
            if l.get("place") == body.place:
                left = [i["text"] for i in l.get("items", []) if not i.get("done") and not i.get("suggested")]
                if left:
                    items[l["title"]] = left[:12]
    if not open_errands and not items:
        return quiet

    decision = None
    if assistant.enabled:
        try:
            decision = parse_decision(await assistant.rewrite(decision_prompt(
                _name(user), body.place, body.name or PLACE_NAMES[body.place], open_errands, items,
                moving_fast=(body.speed or 0) > 8)))
        except Exception as exc:
            log.warning("place decision failed: %s", exc)
    if decision is None:      # no model: a plain reminder, still at most once per cooldown
        things = [e["what"] for e in open_errands] + [f"{t}: {', '.join(v[:4])}" for t, v in items.items()]
        decision = {"notify": True, "title": f"Near {body.name or PLACE_NAMES[body.place]}",
                    "body": "; ".join(things)[:300]}
    if decision["notify"] and decision["title"]:
        errands.nudged(user["id"], body.place)
        inbox.add(decision["title"], decision["body"], kind="message", user_id=user["id"])
        audit("Got a reminder near", body.name or PLACE_NAMES[body.place])
    return decision


# ---------- Backups ----------

@app.get("/api/backups", dependencies=[Depends(require_token)])
async def backup_status() -> dict:
    require_owner()
    return backups.status()


@app.post("/api/backups", dependencies=[Depends(require_token)])
async def backup_now() -> dict:
    require_owner()
    if not backups.enabled:
        raise HTTPException(status_code=404, detail="BACKUP_DIR isn't set")
    try:
        item = await asyncio.to_thread(backups.run)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Backup failed: {exc.__class__.__name__}")
    audit("Backed up the gateway", item["name"])
    return item


async def _backup_loop() -> None:
    from datetime import datetime, timedelta
    try:
        hour, minute = (int(x) for x in settings.backup_time.split(":"))
    except ValueError:
        log.warning("BACKUP_TIME %r is not HH:MM; nightly backups disabled", settings.backup_time)
        return
    while True:
        now = datetime.now()
        target = now.replace(hour=hour, minute=minute, second=0, microsecond=0)
        if target <= now:
            target += timedelta(days=1)
        await asyncio.sleep((target - now).total_seconds())
        try:
            await asyncio.to_thread(backups.run)
        except Exception:
            await alerts.raise_alert("warning", "Gateway backup failed", backups.last_error or "", "DAX gateway")
        try:
            purge_due_deletions()
        except Exception:
            log.exception("deletion purge failed")


# ---------- "Delete my data" ----------
# Asking ends the person's access straight away. Their data is kept for 180 days, then removed,
# unless the owner puts it on hold (for example for legal reasons). The owner can also restore them.

@app.post("/api/me/deletion", dependencies=[Depends(require_token)])
async def request_deletion() -> dict:
    user = me()
    if is_owner(user):
        raise HTTPException(status_code=400, detail="The owner's data can't be deleted this way.")
    user["deletion"] = {"requested_at": time.time()}
    user["active"] = False
    saved = accounts.save(user)
    accounts.revoke_devices(user["id"])
    audit("Asked to have their data deleted", _name(user))
    await alerts.push("Data deletion request", f"{_name(user)} asked to have their data deleted. "
                      "It's kept for 180 days unless you put it on hold.", "info")
    return {"ok": True, "purge_after": saved["deletion"]["purge_after"]}


class HoldIn(BaseModel):
    hold: bool
    reason: Optional[str] = None


@app.post("/api/users/{user_id}/deletion/hold", dependencies=[Depends(require_token)])
async def deletion_hold(user_id: str, body: HoldIn) -> dict:
    require_owner()
    person = accounts.get(user_id)
    if not person or not person.get("deletion"):
        raise HTTPException(status_code=404, detail="No deletion request for this person.")
    person["deletion"]["hold"] = body.hold
    person["deletion"]["hold_reason"] = body.reason if body.hold else None
    saved = accounts.save(person)
    audit("Put a hold on deleting" if body.hold else "Removed the hold on deleting", _name(person))
    return public_user(saved)


@app.post("/api/users/{user_id}/deletion/cancel", dependencies=[Depends(require_token)])
async def deletion_cancel(user_id: str) -> dict:
    """Restore someone who asked to be deleted (their access stays off until you turn it on)."""
    require_owner()
    person = accounts.get(user_id)
    if not person or not person.get("deletion"):
        raise HTTPException(status_code=404, detail="No deletion request for this person.")
    person["deletion"] = None
    saved = accounts.save(person)
    audit("Cancelled the data deletion for", _name(person))
    return public_user(saved)


def purge_due_deletions(now: float | None = None) -> list[str]:
    now = now or time.time()
    purged = []
    for person in accounts.all():
        d = person.get("deletion")
        if not d or d.get("hold") or d["purge_after"] > now:
            continue
        uid = person["id"]
        inbox.forget_user(uid)
        list_store.forget_user(uid)
        errands.forget_user(uid)
        presence.forget(uid)
        activity.anonymize(uid)
        accounts.delete(uid)
        audit("Deleted the data of a former member", "180 days after their request",
              user={"id": None, "first_name": "DAX"})
        purged.append(uid)
    return purged


# ---------- Activity log ----------

@app.get("/api/activity", dependencies=[Depends(require_token)])
async def get_activity(person: Optional[str] = None) -> dict:
    """The owner sees everyone's activity; everyone else sees their own."""
    user = me()
    if is_owner(user):
        return {"events": activity.list(user_id=person)}
    return {"events": activity.list(user_id=user["id"])}


# ---------- Who's home ----------

class PresenceIn(BaseModel):
    home: bool


@app.post("/api/presence", dependencies=[Depends(require_token)])
async def report_presence(body: PresenceIn) -> dict:
    """Each phone reports when it arrives at or leaves home."""
    if presence.set(me()["id"], body.home):
        audit("Arrived home" if body.home else "Left home", "Home")
    return {"ok": True}


@app.get("/api/presence", dependencies=[Depends(require_token)])
async def get_presence() -> dict:
    user = me()
    if not (user.get("role") in ("owner", "admin") or allows(user, "app.presence")):
        raise HTTPException(status_code=403, detail="You don't have access to this.")
    states = presence.all()
    return {"people": [{
        "id": u["id"], "first_name": u["first_name"], "last_name": u["last_name"],
        "home": states.get(u["id"], {}).get("home"), "since": states.get(u["id"], {}).get("since"),
    } for u in accounts.all() if u.get("active", True)]}


# ---------- Server controls ----------

GUEST_ACTIONS = {"start": "start", "shutdown": "shutdown", "reboot": "reboot", "stop": "stop"}


@app.post("/api/guests/{node}/{kind}/{vmid}/{action}", dependencies=[Depends(require_token)])
async def guest_power(node: str, kind: str, vmid: int, action: str) -> dict:
    """Start, shut down, reboot or force-stop a VM or container. The app asks for Face ID first."""
    if me().get("role") not in ("owner", "admin"):
        raise HTTPException(status_code=403, detail="Only the owner or an admin can do this.")
    if kind not in ("qemu", "lxc") or action not in GUEST_ACTIONS or not _SAFE_NAME.match(node):
        raise HTTPException(status_code=400, detail="unsupported action")
    try:
        task = await proxmox.power(node, kind, vmid, GUEST_ACTIONS[action])
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"Proxmox refused: {exc.__class__.__name__}")
    audit({"start": "Started", "shutdown": "Shut down", "reboot": "Rebooted", "stop": "Force-stopped"}[action],
          f"{kind.upper()} {vmid} on {node}")
    return {"ok": True, "task": task}


# ---------- Lists ----------

@app.get("/api/lists", dependencies=[Depends(require_token)])
async def get_lists() -> dict:
    need("app.lists")
    return {"lists": list_store.all(me()["id"])}


@app.put("/api/lists/{list_id}", dependencies=[Depends(require_token)])
async def put_list(list_id: str, request: Request) -> dict:
    """The app sends the whole list after each change (last write wins)."""
    need("app.lists")
    data = await request.json()
    if not isinstance(data, dict):
        raise HTTPException(status_code=400, detail="expected a list object")
    user_id = me()["id"]
    existing = list_store.get(list_id)
    if existing is None:
        data["owner_id"] = user_id                       # new lists belong to whoever made them
    else:
        from .lists import can_see
        if not can_see(existing, user_id):
            raise HTTPException(status_code=403, detail="That list isn't shared with you.")
        data["owner_id"] = existing.get("owner_id", "owner")
        if user_id != data["owner_id"]:
            data["shared_with"] = existing.get("shared_with", [])   # only the list's owner changes sharing
    data["id"] = list_id
    return list_store.put(data)


@app.delete("/api/lists/{list_id}", dependencies=[Depends(require_token)])
async def delete_list(list_id: str) -> dict:
    need("app.lists")
    existing = list_store.get(list_id)
    if existing is not None and existing.get("owner_id", "owner") != me()["id"]:
        raise HTTPException(status_code=403, detail="Only the person who owns a list can delete it.")
    list_store.delete(list_id)
    audit("Deleted list", existing["title"] if existing else list_id)
    return {"ok": True}


@app.get("/api/people/directory", dependencies=[Depends(require_token)])
async def people_directory() -> dict:
    """Names only, so anyone can pick who to share a list with."""
    return {"people": [{"id": u["id"], "first_name": u["first_name"], "last_name": u["last_name"]}
                       for u in accounts.all() if u.get("active", True)]}


# ---------- Dashboard feeds, links ----------

@app.get("/api/ops", dependencies=[Depends(require_token)])
async def ops() -> dict:
    need("app.systems")
    return await feeds.ops()


@app.get("/api/links", dependencies=[Depends(require_token)])
async def links() -> dict:
    need("app.systems")
    return {"links": load_links(settings.links_file)}


# ---------- Frigate ----------

def _require_frigate() -> None:
    if not frigate.enabled:
        raise HTTPException(status_code=404, detail="Frigate is not configured (FRIGATE_URL)")


@app.get("/api/cameras", dependencies=[Depends(require_token)])
async def cameras() -> dict:
    _require_frigate()
    need("app.cameras")
    try:
        return {"cameras": [c for c in await frigate.cameras() if allows(me(), f"camera.{c['name']}")]}
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"Frigate unreachable: {exc.__class__.__name__}")


@app.get("/api/cameras/events", dependencies=[Depends(require_token)])
async def camera_events(limit: int = 30) -> dict:
    _require_frigate()
    try:
        need("app.cameras")
        events = await frigate.events(limit=max(1, min(limit, 100)))
        return {"events": [e for e in events if allows(me(), f"camera.{e['camera']}")]}
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"Frigate unreachable: {exc.__class__.__name__}")


_SAFE_NAME = __import__("re").compile(r"^[A-Za-z0-9_.-]+$")


@app.get("/api/cameras/events/{event_id}/thumbnail.jpg", dependencies=[Depends(require_token)])
async def event_thumbnail(event_id: str) -> Response:
    _require_frigate()
    if not _SAFE_NAME.match(event_id):
        raise HTTPException(status_code=400, detail="bad id")
    need("app.cameras")
    if not allows(me(), "app.systems"):
        events = {e["id"]: e for e in await frigate.events(limit=100)}
        if event_id not in events or not allows(me(), f"camera.{events[event_id]['camera']}"):
            raise HTTPException(status_code=403, detail="You don't have access to this camera.")
    try:
        content, kind = await frigate.image(f"/api/events/{event_id}/thumbnail.jpg")
    except Exception:
        raise HTTPException(status_code=404, detail="no thumbnail")
    return Response(content=content, media_type=kind, headers={"Cache-Control": "private, max-age=3600"})


@app.get("/api/cameras/{camera}/latest.jpg", dependencies=[Depends(require_token)])
async def camera_latest(camera: str, h: int = 360) -> Response:
    _require_frigate()
    if not _SAFE_NAME.match(camera):
        raise HTTPException(status_code=400, detail="bad camera name")
    need("app.cameras")
    need(f"camera.{camera}")
    try:
        content, kind = await frigate.image(f"/api/{camera}/latest.jpg", {"h": max(120, min(h, 1080))})
    except Exception:
        raise HTTPException(status_code=502, detail="snapshot unavailable")
    return Response(content=content, media_type=kind, headers={"Cache-Control": "no-store"})


# ---------- Daily briefing ----------

async def compose_briefing() -> dict:
    summary = await build_summary()
    ops_data = await feeds.ops() if feeds.enabled else {}
    lines = ["## Systems",
             f"- Nodes online: {summary['nodes_online']}/{summary['nodes_total']}",
             f"- Services up: {summary['monitors_up']}/{summary['monitors_total']}",
             f"- Open alerts: {summary['active_alerts']}"]
    for a in alerts.list(include_acknowledged=False, limit=5):
        lines.append(f"- **{a['title']}**")
    if ops_data.get("backups"):
        b = ops_data["backups"]
        lines.append(f"- Backups: {b['current']} of {b['total']} current, {b['overdue']} overdue, {b['missing']} missing")
    for u in ops_data.get("ups") or []:
        lines.append(f"- {u['name']}: {u['health']}, battery {u.get('battery')}%")
    for c in ops_data.get("certificates") or []:
        if c.get("days") is not None and c["days"] <= 30:
            lines.append(f"- Certificate **{c['name']}** expires in {c['days']} days")
    if home.enabled:
        try:
            ents = (await home.home())["entities"]
            on = [e["name"] for e in ents if e["domain"] == "light" and e["state"] == "on"]
            open_ = [e["name"] for e in ents if e["domain"] == "binary_sensor" and e["state"] == "on"
                     and e.get("device_class") in ("door", "window", "garage_door", "opening")]
            lines += ["", "## Home", f"- Lights on: {len(on)}"]
            if open_:
                lines.append("- Open: " + ", ".join(open_))
        except Exception:
            pass
    body = "\n".join(lines)
    if assistant.enabled:
        try:
            reply = await assistant.rewrite(
                "Rewrite this status report as my short, friendly morning briefing in Markdown with ## headings "
                "and bullet points. Keep every fact and add nothing.\n\n" + body)
            if reply and len(reply) > 40:
                body = reply
        except Exception as exc:
            log.warning("briefing rewrite failed: %s", exc)
    return inbox.add("Morning briefing", body, kind="briefing")


@app.post("/api/briefing", dependencies=[Depends(require_token)])
async def briefing_now() -> dict:
    """Create a briefing immediately (also handy for testing)."""
    if current_user.get(None) is not None:
        require_owner()
    item = await compose_briefing()
    await alerts.push("Your morning briefing is ready", "Open DAXMobile to read it.", "info")
    return item


async def _briefing_loop() -> None:
    from datetime import datetime, timedelta
    try:
        hour, minute = (int(x) for x in settings.briefing_time.split(":"))
    except ValueError:
        log.warning("BRIEFING_TIME %r is not HH:MM; daily briefing disabled", settings.briefing_time)
        return
    while True:
        now = datetime.now()
        target = now.replace(hour=hour, minute=minute, second=0, microsecond=0)
        if target <= now:
            target += timedelta(days=1)
        await asyncio.sleep((target - now).total_seconds())
        try:
            await briefing_now()
        except Exception:
            log.exception("daily briefing failed")


@app.on_event("startup")
async def _start_background() -> None:
    if settings.briefing_time.strip().lower() not in ("", "off", "none"):
        asyncio.create_task(_briefing_loop())
    asyncio.create_task(_sentry_watch_loop())
    if backups.enabled and settings.backup_time.strip().lower() not in ("", "off", "none"):
        asyncio.create_task(_backup_loop())


# ---------- Uptime Kuma webhook ----------
# In Kuma: Settings > Notifications > Webhook, URL http://<gateway>:8088/webhooks/kuma?secret=<KUMA_WEBHOOK_SECRET>,
# body "Preset - application/json".

@app.post("/webhooks/kuma")
async def kuma_webhook(request: Request, secret: str = "") -> dict:
    if not settings.kuma_webhook_secret or not secrets.compare_digest(secret, settings.kuma_webhook_secret):
        raise HTTPException(status_code=401, detail="invalid secret")
    payload = await request.json()
    heartbeat = payload.get("heartbeat") or {}
    monitor = payload.get("monitor") or {}
    name = monitor.get("name") or "Uptime Kuma"
    key = f"kuma:{monitor.get('id', name)}"
    status = heartbeat.get("status")
    detail = heartbeat.get("msg") or payload.get("msg") or ""

    if not heartbeat:  # Kuma's "Test" button
        await alerts.raise_alert("info", "Uptime Kuma test", payload.get("msg", "Test notification"), "Uptime Kuma")
    elif status == 0:
        await alerts.raise_alert("critical", f"{name} is down", detail, "Uptime Kuma", dedupe_key=key)
    elif status == 1:
        alerts.resolve(key)
        await alerts.raise_alert("info", f"{name} is back up", detail, "Uptime Kuma", dedupe_key=None)
        # The recovery is informational: mark it read straight away so it doesn't count as open.
        for a in alerts.list(include_acknowledged=False, limit=5):
            if a["title"] == f"{name} is back up":
                alerts.acknowledge(a["id"])
    elif status == 3:
        await alerts.raise_alert("info", f"{name} entered maintenance", detail, "Uptime Kuma", push=False)
    return {"ok": True}
