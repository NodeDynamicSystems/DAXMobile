"""Read-only access to Proxmox VE and Uptime Kuma."""
from __future__ import annotations

import re

import httpx

from .config import Settings

KUMA_STATUS = {"0": "down", "1": "up", "2": "pending", "3": "maintenance"}
_METRIC_LINE = re.compile(r'^(?P<name>[a-zA-Z_:][a-zA-Z0-9_:]*)\{(?P<labels>.*)\}\s+(?P<value>\S+)$')
_LABEL = re.compile(r'(\w+)="((?:[^"\\]|\\.)*)"')


class ProxmoxClient:
    def __init__(self, settings: Settings):
        self.enabled = settings.proxmox_enabled
        self._client = httpx.AsyncClient(
            base_url=f"{settings.proxmox_url}/api2/json",
            headers={"Authorization": f"PVEAPIToken={settings.proxmox_token_id}={settings.proxmox_token_secret}"},
            verify=settings.proxmox_verify_tls,
            timeout=10,
        ) if self.enabled else None

    async def _get(self, path: str, **params):
        assert self._client is not None
        r = await self._client.get(path, params=params or None)
        r.raise_for_status()
        return r.json()["data"]

    async def nodes(self) -> list[dict]:
        if not self.enabled:
            return []
        data = await self._get("/nodes")
        return [
            {
                "name": n.get("node", "?"),
                "status": n.get("status", "unknown"),
                "cpu": float(n.get("cpu") or 0),
                "mem_used": float(n.get("mem") or 0),
                "mem_total": float(n.get("maxmem") or 0),
                "disk_used": float(n.get("disk") or 0),
                "disk_total": float(n.get("maxdisk") or 0),
                "uptime": float(n.get("uptime") or 0),
            }
            for n in data
        ]

    async def guests(self) -> list[dict]:
        if not self.enabled:
            return []
        data = await self._get("/cluster/resources", type="vm")
        return [
            {
                "vmid": int(g.get("vmid", 0)),
                "name": g.get("name") or f"guest-{g.get('vmid')}",
                "type": g.get("type", "qemu"),
                "node": g.get("node", "?"),
                "status": g.get("status", "unknown"),
                "cpu": float(g.get("cpu") or 0),
                "mem": float(g.get("mem") or 0),
                "maxmem": float(g.get("maxmem") or 0),
                "uptime": float(g.get("uptime") or 0),
            }
            for g in data
            if g.get("template") != 1
        ]


async def _power(self, node: str, kind: str, vmid: int, action: str) -> str:
    assert self._client is not None
    r = await self._client.post(f"/nodes/{node}/{kind}/{vmid}/status/{action}")
    r.raise_for_status()
    return str(r.json().get("data", ""))


ProxmoxClient.power = _power   # needs VM.PowerMgmt on the token (see README)


class KumaClient:
    """Uses Uptime Kuma's Prometheus /metrics endpoint (Settings > API Keys)."""

    def __init__(self, settings: Settings):
        self.enabled = settings.kuma_enabled
        auth = ("", settings.kuma_api_key) if settings.kuma_api_key else None
        self._client = httpx.AsyncClient(base_url=settings.kuma_url, auth=auth, timeout=10) if self.enabled else None

    async def monitors(self) -> list[dict]:
        if not self.enabled:
            return []
        assert self._client is not None
        r = await self._client.get("/metrics")
        r.raise_for_status()
        return parse_kuma_metrics(r.text)


def parse_kuma_metrics(text: str) -> list[dict]:
    monitors: dict[str, dict] = {}
    for line in text.splitlines():
        m = _METRIC_LINE.match(line.strip())
        if not m or m["name"] not in ("monitor_status", "monitor_response_time"):
            continue
        labels = dict(_LABEL.findall(m["labels"]))
        name = labels.get("monitor_name", "?")
        key = labels.get("monitor_id") or name
        entry = monitors.setdefault(key, {
            "name": name,
            "type": labels.get("monitor_type", ""),
            "url": _clean(labels.get("monitor_url")) or _host_port(labels),
            "status": "pending",
            "response_ms": None,
        })
        value = m["value"]
        if m["name"] == "monitor_status":
            entry["status"] = KUMA_STATUS.get(value.split(".")[0], "pending")
        else:
            try:
                entry["response_ms"] = float(value)
            except ValueError:
                pass
    return list(monitors.values())


def _clean(value: str | None) -> str | None:
    if not value or value in ("null", "https://", "http://"):
        return None
    return value


def _host_port(labels: dict) -> str | None:
    host = _clean(labels.get("monitor_hostname"))
    if not host:
        return None
    port = _clean(labels.get("monitor_port"))
    return f"{host}:{port}" if port else host
