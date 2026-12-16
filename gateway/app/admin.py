"""Emergency commands, run on the server:

    docker compose exec gateway python -m app.admin devices
    docker compose exec gateway python -m app.admin signout <device-id>
    docker compose exec gateway python -m app.admin signout-owner      # every owner device, e.g. lost phone
    docker compose exec gateway python -m app.admin new-master-key     # prints a new key to put in .env
"""
from __future__ import annotations

import secrets
import sys
from datetime import datetime

from .accounts import OWNER_ID, Accounts
from .config import load as load_settings


def main(argv: list[str]) -> int:
    if not argv or argv[0] in ("-h", "--help", "help"):
        print(__doc__)
        return 0
    command = argv[0]
    if command == "new-master-key":
        print(secrets.token_urlsafe(32))
        print("\nPut this in .env as DAX_API_TOKEN=..., then: docker compose up -d", file=sys.stderr)
        return 0
    accounts = Accounts(load_settings())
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
