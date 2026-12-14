"""DAX gateway: the single API that DAXMobile talks to."""
from __future__ import annotations

import asyncio
import logging
import secrets
from typing import Any, Optional

from fastapi import Depends, FastAPI, HTTPException, Request
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from pydantic import BaseModel, Field

from . import config
from .alerts import AlertStore
from .assistant import Assistant
from .infra import KumaClient, ProxmoxClient

VERSION = "0.1.0"

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
log = logging.getLogger("dax")

settings = config.load()
proxmox = ProxmoxClient(settings)
kuma = KumaClient(settings)
alerts = AlertStore(settings)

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


assistant = Assistant(settings, {
    "get_infrastructure_summary": lambda _a: build_summary(),
    "list_proxmox_nodes": lambda _a: proxmox.nodes(),
    "list_proxmox_guests": tool_guests,
    "list_service_monitors": tool_monitors,
    "list_alerts": tool_alerts,
})


# ---------- API ----------

@app.get("/api/health", dependencies=[Depends(require_token)])
async def health() -> dict:
    llm_ok, pve_ok, kuma_ok = await asyncio.gather(assistant.ping(), _reachable(proxmox.nodes()), _reachable(kuma.monitors()))
    return {"status": "ok", "version": VERSION, "llm": llm_ok,
            "proxmox": pve_ok and proxmox.enabled, "kuma": kuma_ok and kuma.enabled}


async def _reachable(coro) -> bool:
    try:
        await coro
        return True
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
    try:
        reply, used = await assistant.chat([m.model_dump() for m in body.messages], body.context)
    except Exception as exc:
        log.exception("chat failed")
        raise HTTPException(status_code=502, detail=f"Language model error: {exc.__class__.__name__}")
    return {"reply": reply, "tools_used": used}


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
