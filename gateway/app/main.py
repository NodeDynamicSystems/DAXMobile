"""DAX gateway: the single API that DAXMobile talks to."""
from __future__ import annotations

import asyncio
import contextvars
import logging
import secrets
import time
import uuid
from typing import Any, Optional

from fastapi import Depends, FastAPI, HTTPException, Request, Response
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from pydantic import BaseModel, Field

from . import config
from .alerts import AlertStore
from .extras import DashboardFeeds, FrigateClient, Inbox, load_links
from .lists import LIST_TOOLS, ListStore, make_list_tools
from .assistant import HOME_TOOLS, TOOLS, Assistant
from .homeassistant import ACTIONS, SENSITIVE, HomeAssistantClient, describe
from .infra import KumaClient, ProxmoxClient

VERSION = "0.4.0"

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

# Device changes requested by Ask DAX wait here until the owner confirms them in the app.
PENDING_TTL = 300
pending_actions: dict[str, dict] = {}
_chat_pending: contextvars.ContextVar[list] = contextvars.ContextVar("chat_pending")

app = FastAPI(title="DAX gateway", version=VERSION, docs_url=None, redoc_url=None)
bearer = HTTPBearer(auto_error=False)


def require_token(creds: Optional[HTTPAuthorizationCredentials] = Depends(bearer)) -> None:
    if creds is None or not secrets.compare_digest(creds.credentials, settings.api_token):
        raise HTTPException(status_code=401, detail="invalid token")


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
    }
    pending_actions[item["id"]] = item
    return item


async def tool_send_to_phone(args: dict) -> dict:
    title = str(args.get("title") or "Message from DAX")[:120]
    body = str(args.get("body") or "")
    sensitive = bool(args.get("sensitive"))
    kind = args.get("kind") if args.get("kind") in ("message", "project", "briefing", "security") else "message"
    item = inbox.add(title, body, kind=kind, sensitive=sensitive)
    # Sensitive content never goes through ntfy: the push only says something arrived.
    await alerts.push(title if not sensitive else "DAX sent you something sensitive",
                      "Open DAXMobile to read it." if sensitive else body[:180], "info")
    return {"status": "sent", "id": item["id"]}


async def tool_camera_detections(args: dict) -> list[dict]:
    events = await frigate.events(limit=int(args.get("limit") or 20))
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

tools = {
    "get_infrastructure_summary": lambda _a: build_summary(),
    "list_proxmox_nodes": lambda _a: proxmox.nodes(),
    "list_proxmox_guests": tool_guests,
    "list_service_monitors": tool_monitors,
    "list_alerts": tool_alerts,
}
specs = list(TOOLS) + SEND_TOOLS + LIST_TOOLS
tools["send_to_phone"] = tool_send_to_phone
tools.update(make_list_tools(list_store))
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
    return await build_summary()


@app.get("/api/nodes", dependencies=[Depends(require_token)])
async def nodes() -> dict:
    try:
        n, g = await asyncio.gather(proxmox.nodes(), proxmox.guests())
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"Proxmox unreachable: {exc.__class__.__name__}")
    return {"nodes": n, "guests": g}


@app.get("/api/monitors", dependencies=[Depends(require_token)])
async def monitors() -> dict:
    try:
        return {"monitors": await kuma.monitors()}
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"Uptime Kuma unreachable: {exc.__class__.__name__}")


@app.get("/api/alerts", dependencies=[Depends(require_token)])
async def list_alerts() -> dict:
    return {"alerts": alerts.list()}


@app.post("/api/alerts/{alert_id}/ack", dependencies=[Depends(require_token)])
async def ack_alert(alert_id: str) -> dict:
    if not alerts.acknowledge(alert_id):
        raise HTTPException(status_code=404, detail="no such alert")
    return {"ok": True}


class ChatMessageIn(BaseModel):
    role: str
    content: str = Field(max_length=20000)


class ChatIn(BaseModel):
    messages: list[ChatMessageIn] = Field(min_length=1, max_length=40)
    context: dict[str, Any] = {}


@app.post("/api/chat", dependencies=[Depends(require_token)])
async def chat(body: ChatIn) -> dict:
    collected: list[dict] = []
    _chat_pending.set(collected)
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
    try:
        return await home.home()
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


@app.post("/api/actions/{action_id}/confirm", dependencies=[Depends(require_token)])
async def confirm_action(action_id: str) -> dict:
    item = pending_actions.pop(action_id, None)
    if item is None or item["expires_at"] < time.time():
        raise HTTPException(status_code=410, detail="That request has expired. Ask again.")
    return await _perform(item["entity_id"], item["action"], item["value"])


@app.post("/api/actions/{action_id}/cancel", dependencies=[Depends(require_token)])
async def cancel_action(action_id: str) -> dict:
    pending_actions.pop(action_id, None)
    return {"ok": True}


async def _perform(entity_id: str, action: str, value: Optional[float]) -> dict:
    try:
        entity = await home.perform(entity_id, action, value)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    except Exception as exc:
        log.exception("home action failed")
        raise HTTPException(status_code=502, detail=f"Home Assistant error: {exc.__class__.__name__}")
    log.info("home action %s %s %s", action, entity_id, value if value is not None else "")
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


@app.get("/api/inbox", dependencies=[Depends(require_token)])
async def list_inbox() -> dict:
    return {"items": inbox.list()}


@app.post("/api/inbox", dependencies=[Depends(require_token)])
async def add_inbox(body: InboxIn) -> dict:
    """For DAX, scripts and automations on your server: put something in the owner's Inbox."""
    item = inbox.add(body.title, body.body, kind=body.kind, sensitive=body.sensitive, source=body.source,
                     link=body.link, attachment_name=body.attachment_name)
    if body.notify:
        await alerts.push(body.title if not body.sensitive else "DAX sent you something sensitive",
                          "Open DAXMobile to read it." if body.sensitive else body.body[:180], "info")
    return item


@app.post("/api/inbox/{item_id}/read", dependencies=[Depends(require_token)])
async def inbox_read(item_id: str) -> dict:
    if not inbox.set_read(item_id, True):
        raise HTTPException(status_code=404, detail="no such item")
    return {"ok": True}


@app.post("/api/inbox/{item_id}/unread", dependencies=[Depends(require_token)])
async def inbox_unread(item_id: str) -> dict:
    if not inbox.set_read(item_id, False):
        raise HTTPException(status_code=404, detail="no such item")
    return {"ok": True}


@app.delete("/api/inbox/{item_id}", dependencies=[Depends(require_token)])
async def inbox_delete(item_id: str) -> dict:
    inbox.delete(item_id)
    return {"ok": True}


# ---------- Lists ----------

@app.get("/api/lists", dependencies=[Depends(require_token)])
async def get_lists() -> dict:
    return {"lists": list_store.all()}


@app.put("/api/lists/{list_id}", dependencies=[Depends(require_token)])
async def put_list(list_id: str, request: Request) -> dict:
    """The app sends the whole list after each change (last write wins)."""
    data = await request.json()
    if not isinstance(data, dict):
        raise HTTPException(status_code=400, detail="expected a list object")
    data["id"] = list_id
    return list_store.put(data)


@app.delete("/api/lists/{list_id}", dependencies=[Depends(require_token)])
async def delete_list(list_id: str) -> dict:
    list_store.delete(list_id)
    return {"ok": True}


# ---------- Dashboard feeds, links ----------

@app.get("/api/ops", dependencies=[Depends(require_token)])
async def ops() -> dict:
    return await feeds.ops()


@app.get("/api/links", dependencies=[Depends(require_token)])
async def links() -> dict:
    return {"links": load_links(settings.links_file)}


# ---------- Frigate ----------

def _require_frigate() -> None:
    if not frigate.enabled:
        raise HTTPException(status_code=404, detail="Frigate is not configured (FRIGATE_URL)")


@app.get("/api/cameras", dependencies=[Depends(require_token)])
async def cameras() -> dict:
    _require_frigate()
    try:
        return {"cameras": await frigate.cameras()}
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"Frigate unreachable: {exc.__class__.__name__}")


@app.get("/api/cameras/events", dependencies=[Depends(require_token)])
async def camera_events(limit: int = 30) -> dict:
    _require_frigate()
    try:
        return {"events": await frigate.events(limit=max(1, min(limit, 100)))}
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"Frigate unreachable: {exc.__class__.__name__}")


_SAFE_NAME = __import__("re").compile(r"^[A-Za-z0-9_.-]+$")


@app.get("/api/cameras/events/{event_id}/thumbnail.jpg", dependencies=[Depends(require_token)])
async def event_thumbnail(event_id: str) -> Response:
    _require_frigate()
    if not _SAFE_NAME.match(event_id):
        raise HTTPException(status_code=400, detail="bad id")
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
