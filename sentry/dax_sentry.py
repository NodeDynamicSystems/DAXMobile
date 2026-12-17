#!/usr/bin/env python3
"""DAX Sentry agent for Linux (Proxmox hosts, servers, Linux laptops).

Watches for USB devices being plugged in and wired network ports getting a link, and
reports them to your DAX gateway, which alerts you about anything it doesn't know. If DAX
answers that a USB device is denied (or unknown, with blocking on), it is switched off.
No extra packages needed: it reads /sys every 2 seconds.

Config: /etc/dax-sentry.conf (readable by root only)
    GATEWAY=https://dax-gateway.your-tailnet.ts.net
    KEY=sentry_...
"""
from __future__ import annotations

import json
import os
import platform
import ssl
import sys
import time
import urllib.request

CONFIG = os.environ.get("DAX_SENTRY_CONFIG", "/etc/dax-sentry.conf")
POLL = 2
HEARTBEAT = 60


def load_config() -> dict:
    values = {}
    with open(CONFIG) as fh:
        for line in fh:
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                values[k.strip()] = v.strip()
    if not values.get("GATEWAY") or not values.get("KEY"):
        sys.exit(f"{CONFIG} needs GATEWAY= and KEY=")
    return values


def _read(path: str) -> str:
    try:
        with open(path) as fh:
            return fh.read().strip()
    except OSError:
        return ""


def usb_devices() -> dict[str, str]:
    """Every plugged-in USB device (not hubs built into the machine), id -> description."""
    found = {}
    base = "/sys/bus/usb/devices"
    for name in os.listdir(base) if os.path.isdir(base) else []:
        if ":" in name or name.startswith("usb"):          # interfaces and root hubs
            continue
        path = os.path.join(base, name)
        vid, pid = _read(f"{path}/idVendor"), _read(f"{path}/idProduct")
        if not vid:
            continue
        serial = _read(f"{path}/serial")
        ident = f"usb:{vid}:{pid}:{serial or 'port-' + name}"
        desc = " ".join(x for x in (_read(f"{path}/manufacturer"), _read(f"{path}/product")) if x) or f"USB {vid}:{pid}"
        found[ident] = f"{desc} (port {name})"
    return found


def wired_links() -> dict[str, str]:
    """Physical wired network ports that have a cable connected (link up), id -> description."""
    found = {}
    base = "/sys/class/net"
    for iface in os.listdir(base) if os.path.isdir(base) else []:
        path = os.path.join(base, iface)
        if not os.path.exists(f"{path}/device") or os.path.exists(f"{path}/wireless"):
            continue                                           # virtual (bridges, taps, VMs) or Wi-Fi
        if _read(f"{path}/carrier") != "1":
            continue
        speed = _read(f"{path}/speed")
        found[f"net:{iface}"] = f"Cable on {iface} ({_read(f'{path}/address')}{', ' + speed + ' Mb/s' if speed and speed != '-1' else ''})"
    return found


def snapshot() -> dict[str, tuple[str, str]]:
    snap = {k: ("usb", v) for k, v in usb_devices().items()}
    snap.update({k: ("net", v) for k, v in wired_links().items()})
    return snap


def block(ids: list[str]) -> None:
    """Switch off USB devices DAX says aren't allowed (Linux USB authorization)."""
    ports = {}
    base = "/sys/bus/usb/devices"
    for name in os.listdir(base) if os.path.isdir(base) else []:
        if ":" in name or name.startswith("usb"):
            continue
        path = os.path.join(base, name)
        vid, pid, serial = _read(f"{path}/idVendor"), _read(f"{path}/idProduct"), _read(f"{path}/serial")
        ports[f"usb:{vid}:{pid}:{serial or 'port-' + name}"] = path
    for ident in ids:
        path = ports.get(ident)
        if path:
            try:
                with open(f"{path}/authorized", "w") as fh:
                    fh.write("0")
                print(f"blocked {ident}", flush=True)
            except OSError as exc:
                print(f"couldn't block {ident}: {exc}", file=sys.stderr, flush=True)


def send(cfg: dict, body: dict) -> bool:
    req = urllib.request.Request(cfg["GATEWAY"].rstrip("/") + "/api/sentry/report", method="POST",
                                 data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json", "X-Sentry-Key": cfg["KEY"]})
    ctx = ssl.create_default_context(cafile=cfg.get("CA_FILE") or None)
    try:
        with urllib.request.urlopen(req, timeout=15, context=ctx) as resp:
            if resp.status != 200:
                return False
            reply = json.loads(resp.read() or b"{}")
            if reply.get("block"):
                block(reply["block"])
            return True
    except Exception as exc:                                  # keep running; retry next round
        print(f"report failed: {exc}", file=sys.stderr, flush=True)
        return False


def main() -> None:
    cfg = load_config()
    ident = f"{platform.system()} {platform.release()}"[:40]
    previous = snapshot()
    pending: list[dict] = []
    inventory = lambda snap: [{"kind": k, "id": i, "description": d} for i, (k, d) in snap.items()]
    send(cfg, {"platform": ident, "inventory": inventory(previous), "events": []})
    last_beat = time.time()
    while True:
        time.sleep(POLL)
        current = snapshot()
        for ident_, (kind, desc) in current.items():
            if ident_ not in previous:
                pending.append({"kind": kind, "id": ident_, "description": desc,
                                "action": "added" if kind == "usb" else "link_up"})
        for ident_, (kind, desc) in previous.items():
            if ident_ not in current:
                pending.append({"kind": kind, "id": ident_, "description": desc,
                                "action": "removed" if kind == "usb" else "link_down"})
        previous = current
        if pending or time.time() - last_beat >= HEARTBEAT:
            body = {"platform": ident, "events": pending}
            if not pending:
                body["inventory"] = inventory(current)        # the heartbeat carries the full picture
            if send(cfg, body):
                pending = []
                last_beat = time.time()


if __name__ == "__main__":
    main()
