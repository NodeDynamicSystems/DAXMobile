"""Emergency commands, run on the server:

    docker compose exec gateway python -m app.admin devices
    docker compose exec gateway python -m app.admin signout <device-id>
    docker compose exec gateway python -m app.admin signout-owner      # every owner device, e.g. lost phone
    docker compose exec gateway python -m app.admin new-master-key     # prints a new key to put in .env
    docker compose exec gateway python -m app.admin owner-device "Laptop"   # a key for the laptop page (/console)

Sentry (USB devices and network cables):
    docker compose exec -it gateway python -m app.admin sentry          # go through waiting devices: approve / deny
    docker compose exec gateway python -m app.admin sentry pending
    docker compose exec gateway python -m app.admin sentry approve <number> [--all-machines] [note]
    docker compose exec gateway python -m app.admin sentry deny <number> [--all-machines] [note]
    docker compose exec gateway python -m app.admin sentry list         # the whole device database
"""
from __future__ import annotations

import secrets
import sys
from datetime import datetime

from .accounts import OWNER_ID, Accounts
from .activity import ActivityLog
from .alerts import AlertStore
from .config import load as load_settings
from .sentry import Sentry


def sentry_command(args: list[str]) -> int:
    settings = load_settings()
    sentry, alerts, activity = Sentry(settings), AlertStore(settings), ActivityLog(settings)
    names = {m["id"]: m["name"] for m in sentry.machines()} | {Sentry.ANY: "All machines"}
    pending = sentry.unknown_present()

    def show_pending() -> None:
        if not pending:
            print("Nothing waiting for a decision.")
        for n, e in enumerate(pending, 1):
            when = datetime.fromtimestamp(e["at"]).strftime("%Y-%m-%d %H:%M")
            kind = "USB" if e["kind"] == "usb" else "Network"
            print(f"{n:>2}. [{kind}] {e['description'] or e['device_id']}  on {names.get(e['machine_id'], '?')}  ({when})")

    def decide(event: dict, decision: str, everywhere: bool, note: str | None) -> None:
        scope = Sentry.ANY if everywhere else event["machine_id"]
        sentry.decide(scope, event["device_id"], event["kind"], event["description"], decision, note)
        for mid in ([m["id"] for m in sentry.machines()] if everywhere else [event["machine_id"]]):
            alerts.resolve(f"sentry:{mid}:{event['device_id']}")
        verb = "Approved" if decision == "allow" else "Denied"
        activity.add(OWNER_ID, "Owner", f"{verb} a device on", names.get(scope, "?"), event["description"], "server terminal")
        print(f"{verb}: {event['description'] or event['device_id']} ({names.get(scope, '?')})")

    if not args:                                  # interactive
        show_pending()
        for n, event in enumerate(pending, 1):
            answer = input(f"\n{n}. {event['description']}: [a]pprove, [A]pprove on all machines, [d]eny, [D]eny everywhere, [s]kip? ").strip()
            if answer in ("a", "A", "d", "D"):
                decide(event, "allow" if answer.lower() == "a" else "deny", answer.isupper(), None)
        return 0
    if args[0] == "pending":
        show_pending()
        return 0
    if args[0] == "list":
        for d in sentry.database():
            mark = "APPROVED" if d["decision"] == "allow" else "DENIED  "
            print(f"{mark} {d['kind']:<3} {names.get(d['machine_id'], '?'):<16} {d['description'] or d['device_id']}"
                  + (f"  ({d['note']})" if d.get("note") else ""))
        return 0
    if args[0] in ("approve", "deny") and len(args) >= 2 and args[1].isdigit():
        n = int(args[1])
        if not 1 <= n <= len(pending):
            print("No such number; see: sentry pending")
            return 1
        rest = args[2:]
        everywhere = "--all-machines" in rest
        note = " ".join(a for a in rest if a != "--all-machines") or None
        decide(pending[n - 1], "allow" if args[0] == "approve" else "deny", everywhere, note)
        return 0
    print(__doc__)
    return 2


def main(argv: list[str]) -> int:
    if not argv or argv[0] in ("-h", "--help", "help"):
        print(__doc__)
        return 0
    command = argv[0]
    if command == "new-master-key":
        print(secrets.token_urlsafe(32))
        print("\nPut this in .env as DAX_API_TOKEN=..., then: docker compose up -d", file=sys.stderr)
        return 0
    if command == "sentry":
        return sentry_command(argv[1:])
    accounts = Accounts(load_settings())
    if command == "owner-device" and len(argv) == 2:
        print(accounts.issue_device(OWNER_ID, argv[1]))
        print("\nThis key signs in as you. Paste it into the laptop page once; sign it out any time from "
              "Settings > Signed-in devices.", file=sys.stderr)
        return 0
    if command == "devices":
        names = {u["id"]: f"{u.get('first_name', '')} {u.get('last_name', '')}".strip() for u in accounts.all()}
        names[OWNER_ID] = "Owner"
        for d in accounts.devices():
            used = datetime.fromtimestamp(d["last_used"]).strftime("%Y-%m-%d %H:%M") if d["last_used"] else "never"
            print(f"{d['id']}  {names.get(d['user_id'], d['user_id']):<20} {d['name']:<24} last used {used}")
        return 0
    if command == "signout" and len(argv) == 2:
        ok = accounts.revoke_device(argv[1])
        print("Signed out." if ok else "No such device.")
        return 0 if ok else 1
    if command == "signout-owner":
        print(f"Signed out {accounts.revoke_devices(OWNER_ID)} owner device(s).")
        return 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
