"""DAX gateway: the single API that DAXMobile talks to."""
from __future__ import annotations

import asyncio
import contextvars
import logging
import secrets
import time
import uuid
from typing import Any, Optional

from fastapi import Depends, FastAPI, HTTPException, Request
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from pydantic import BaseModel, Field

from . import config
from .alerts import AlertStore
from .assistant import HOME_TOOLS, TOOLS, Assistant
from .homeassistant import ACTIONS, SENSITIVE, HomeAssistantClient, describe
from .infra import KumaClient, ProxmoxClient

VERSION = "0.2.0"

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
log = logging.getLogger("dax")

settings = config.load()
proxmox = ProxmoxClient(settings)
kuma = KumaClient(settings)
alerts = AlertStore(settings)
home = HomeAssistantClient(settings)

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


tools = {
    "get_infrastructure_summary": lambda _a: build_summary(),
    "list_proxmox_nodes": lambda _a: proxmox.nodes(),
    "list_proxmox_guests": tool_guests,
    "list_service_monitors": tool_monitors,
    "list_alerts": tool_alerts,
}
specs = list(TOOLS)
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
