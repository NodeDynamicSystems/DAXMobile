"""Home Assistant over its REST API (long-lived access token)."""
from __future__ import annotations

import json
import logging
import time

import httpx

from .config import Settings

log = logging.getLogger("dax.ha")

# Entity domains the app shows. Sensors are further limited to useful device classes.
CONTROL_DOMAINS = {"light", "switch", "fan", "cover", "lock", "climate", "scene", "script", "input_boolean"}
SENSOR_CLASSES = {"temperature", "humidity", "power", "energy", "battery", "illuminance", "carbon_dioxide", "pm25"}
BINARY_CLASSES = {"door", "window", "garage_door", "opening", "motion", "occupancy", "presence",
                  "smoke", "moisture", "gas", "carbon_monoxide", "lock", "tamper", "vibration"}

# What the app or the assistant may ask for, per domain -> HA service.
ACTIONS: dict[str, dict[str, str]] = {
    "light": {"turn_on": "turn_on", "turn_off": "turn_off", "toggle": "toggle"},
    "switch": {"turn_on": "turn_on", "turn_off": "turn_off", "toggle": "toggle"},
    "input_boolean": {"turn_on": "turn_on", "turn_off": "turn_off", "toggle": "toggle"},
    "fan": {"turn_on": "turn_on", "turn_off": "turn_off", "toggle": "toggle"},
    "cover": {"open": "open_cover", "close": "close_cover", "stop": "stop_cover"},
    "lock": {"lock": "lock", "unlock": "unlock"},
    "climate": {"set_temperature": "set_temperature", "turn_on": "turn_on", "turn_off": "turn_off"},
    "scene": {"activate": "turn_on"},
    "script": {"run": "turn_on"},
}

# Actions the app must confirm with Face ID, even when you tap them directly.
SENSITIVE = {("lock", "unlock"), ("cover", "open")}

_AREAS_TEMPLATE = (
    "[{% for a in areas() %}"
    '{"id": {{ a | tojson }}, "name": {{ area_name(a) | tojson }}, "entities": {{ area_entities(a) | tojson }}}'
    "{% if not loop.last %},{% endif %}{% endfor %}]"
)


class HomeAssistantClient:
    def __init__(self, settings: Settings):
        self.enabled = bool(settings.ha_url and settings.ha_token)
        self._client = httpx.AsyncClient(
            base_url=f"{settings.ha_url}/api",
            headers={"Authorization": f"Bearer {settings.ha_token}"},
            verify=settings.ha_verify_tls,
            timeout=10,
        ) if self.enabled else None
        self._areas_cache: tuple[float, list[dict]] = (0.0, [])

    async def ping(self) -> bool:
        if not self.enabled:
            return False
        assert self._client is not None
        r = await self._client.get("/")
        return r.status_code == 200

    async def _areas(self) -> list[dict]:
        """Areas and their entities, via a template (the REST API has no area endpoint). Cached 5 min."""
        stamp, cached = self._areas_cache
        if time.time() - stamp < 300:
            return cached
        assert self._client is not None
        try:
            r = await self._client.post("/template", json={"template": _AREAS_TEMPLATE})
            r.raise_for_status()
            areas = json.loads(r.text or "[]")
        except (httpx.HTTPError, json.JSONDecodeError) as exc:
            log.warning("could not read areas: %s", exc)
            areas = cached
        self._areas_cache = (time.time(), areas)
        return areas

    async def home(self) -> dict:
        """Areas plus the entities worth showing, in a compact form."""
        if not self.enabled:
            return {"areas": [], "entities": []}
        assert self._client is not None
        r = await self._client.get("/states")
        r.raise_for_status()
        areas = await self._areas()
        area_of = {e: a["name"] for a in areas for e in a.get("entities", [])}
        entities = [compact(s, area_of.get(s["entity_id"])) for s in r.json()]
        entities = [e for e in entities if e is not None]
        entities.sort(key=lambda e: (e["area"] or "~", e["domain"], e["name"].lower()))
        used = {e["area"] for e in entities if e["area"]}
        return {
            "areas": [{"id": a["id"], "name": a["name"]} for a in areas if a["name"] in used],
            "entities": entities,
        }

    async def state(self, entity_id: str) -> dict | None:
        assert self._client is not None
        r = await self._client.get(f"/states/{entity_id}")
        if r.status_code == 404:
            return None
        r.raise_for_status()
        areas = await self._areas()
        area = next((a["name"] for a in areas if entity_id in a.get("entities", [])), None)
        return compact(r.json(), area, keep_all=True)

    async def perform(self, entity_id: str, action: str, value: float | None = None) -> dict | None:
        domain = entity_id.split(".", 1)[0]
        service = ACTIONS.get(domain, {}).get(action)
        if service is None:
            raise ValueError(f"'{action}' isn't allowed for {domain} entities")
        data: dict = {"entity_id": entity_id}
        if domain == "light" and action == "turn_on" and value is not None:
            data["brightness_pct"] = max(1, min(100, int(value)))
        if domain == "climate" and action == "set_temperature":
            if value is None:
                raise ValueError("set_temperature needs a value")
            data["temperature"] = float(value)
        assert self._client is not None
        r = await self._client.post(f"/services/{domain}/{service}", json=data)
        r.raise_for_status()
        return await self.state(entity_id)


def describe(entity: dict | None, entity_id: str, action: str, value: float | None) -> str:
    """Human description of an action, for confirmation prompts."""
    name = entity["name"] if entity else entity_id
    verbs = {
        "turn_on": "Turn on", "turn_off": "Turn off", "toggle": "Toggle", "open": "Open", "close": "Close",
        "stop": "Stop", "lock": "Lock", "unlock": "Unlock", "activate": "Activate scene", "run": "Run",
        "set_temperature": "Set temperature of",
    }
    text = f"{verbs.get(action, action)} {name}"
    if action == "set_temperature" and value is not None:
        text += f" to {value:g}°"
    elif action == "turn_on" and value is not None and entity_id.startswith("light."):
        text += f" at {int(value)}%"
    return text


def compact(s: dict, area: str | None, keep_all: bool = False) -> dict | None:
    entity_id: str = s["entity_id"]
    domain = entity_id.split(".", 1)[0]
    attrs = s.get("attributes", {})
    device_class = attrs.get("device_class")
    if not keep_all:
        if domain == "sensor":
            if device_class not in SENSOR_CLASSES or area is None:
                return None
        elif domain == "binary_sensor":
            if device_class not in BINARY_CLASSES:
                return None
        elif domain not in CONTROL_DOMAINS:
            return None
        if s.get("state") == "unavailable" and domain in ("sensor", "binary_sensor"):
            return None
    out = {
        "entity_id": entity_id,
        "domain": domain,
        "name": attrs.get("friendly_name") or entity_id,
        "state": s.get("state", "unknown"),
        "area": area,
        "device_class": device_class,
        "unit": attrs.get("unit_of_measurement"),
        "brightness_pct": None,
        "current_temperature": attrs.get("current_temperature"),
        "target_temperature": attrs.get("temperature"),
        "hvac_action": attrs.get("hvac_action"),
        "last_changed": _epoch(s.get("last_changed")),
    }
    if domain == "light" and attrs.get("brightness") is not None:
        out["brightness_pct"] = round(attrs["brightness"] / 255 * 100)
    return out


def _epoch(iso: str | None) -> float | None:
    if not iso:
        return None
    from datetime import datetime
    try:
        return datetime.fromisoformat(iso.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None
