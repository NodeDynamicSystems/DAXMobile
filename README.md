# DAXMobile

Private iPhone app and gateway for the DAX ecosystem: infrastructure monitoring (Proxmox, Uptime Kuma), alerts, and a self-hosted Llama assistant with on-device context.

```
iPhone (DAXMobile, SwiftUI)
   │  HTTPS over Tailscale, Bearer token
   ▼
DAX gateway (FastAPI, Docker)
   ├── Proxmox VE API (read-only token)
   ├── Uptime Kuma /metrics + webhook
   ├── Home Assistant REST API (long-lived token)
   ├── Llama via OpenAI-compatible API (Ollama / llama.cpp)
   └── ntfy (push alerts)
```

| Folder | What it is |
|---|---|
| `ios/` | The app. `project.yml` generates the Xcode project with XcodeGen, so no Mac is needed to edit it. |
| `gateway/` | The backend the app talks to. Runs in Docker on Proxmox. |
| `.github/workflows/ios.yml` | Builds the app on GitHub's macOS runners and uploads it to TestFlight. |

## 1. Run the gateway

On an LXC or VM with Docker and Tailscale:

```sh
git clone https://github.com/NodeDynamicSystems/DAXMobile.git && cd DAXMobile/gateway
cp .env.example .env          # fill it in (see below)
docker compose up -d --build
tailscale serve --bg 8088     # HTTPS at https://<machine>.<tailnet>.ts.net
```

**Proxmox token (read-only).** In the Proxmox shell:

```sh
pveum user add dax@pve
pveum acl modify / --users dax@pve --roles PVEAuditor
pveum user token add dax@pve gateway --privsep 0
```

Put `dax@pve!gateway` in `PROXMOX_TOKEN_ID` and the printed secret in `PROXMOX_TOKEN_SECRET`.

To start, shut down and reboot VMs and containers from the app (Face ID + confirmation, logged in Activity), also give the user power control:

```sh
pveum acl modify /vms --users dax@pve --roles PVEVMUser
```

**Uptime Kuma.** Create an API key under *Settings → API Keys* for `KUMA_API_KEY`. Then add a notification under *Settings → Notifications → Webhook* with URL `https://<gateway>.<tailnet>.ts.net/webhooks/kuma?secret=<KUMA_WEBHOOK_SECRET>` (Kuma's host must be on the tailnet; otherwise set `BIND_ADDRESS` to a LAN address Kuma can reach and use `http://<that address>:8088/...`) and body *Preset – application/json*, and apply it to your monitors. Down/up events become alerts in the app and are pushed via ntfy.

**Llama.** Point `LLM_BASE_URL` at Ollama (`http://<host>:11434/v1`) or llama.cpp's server (`http://<host>:8080/v1`), and set `LLM_MODEL` to a model with tool calling (Llama 3.1 or newer). Models without tool support still work; the gateway then injects a status snapshot instead.

**Home Assistant.** In HA, open your profile → *Security* → *Long-lived access tokens* → *Create token*. Put it in `HA_TOKEN`, and HA's address as the gateway sees it (e.g. `http://192.168.1.50:8123`) in `HA_URL`. The House tab then shows devices by area: lights, switches, fans, covers, locks, thermostats, scenes, scripts, and door/window/motion/temperature/humidity/power sensors. Unlocking a lock or opening a cover asks for Face ID. Ask DAX can control devices too, but every change it proposes waits for you to tap **Confirm**.

**Frigate.** Set `FRIGATE_URL` (e.g. `http://192.168.1.60:5000`). The House → Cameras view shows snapshots and recent detections through the gateway, so Frigate itself stays off the internet.

**Your existing dashboard.** Set `DASHBOARD_URL` to wherever `ups.json`, `backup-health.json` and `health.json` are served. Systems → Health then shows UPS, backups and certificates, and the morning briefing includes them.

**Quick links.** Systems → Links are stored on the phone. To manage them on the server instead, put a private `links.json` in the gateway's data volume (never in this repo):

```json
[{"name": "Nextcloud", "subtitle": "Files", "url": "https://cloud.example", "symbol": "cloud.fill", "group": "Applications & Services"}]
```

**Inbox.** DAX can put things in the app's Inbox itself (the `send_to_phone` tool), and so can any script on your server:

```sh
curl -H "Authorization: Bearer $DAX_API_TOKEN" -H 'Content-Type: application/json' \
  https://dax-gateway.<tailnet>.ts.net/api/inbox -d '{"title":"Backup finished","body":"All 8 VMs backed up."}'
```

Items with `"sensitive": true` are hidden behind Face ID in the app, and their push notification never contains the content. A morning briefing arrives daily at `BRIEFING_TIME`.

### The master key (`DAX_API_TOKEN`)

The master key lives in one place: the `.env` file next to `docker-compose.yml` on the server (`DAX_API_TOKEN=...`). It is never committed to Git and never kept on a phone.

- **Pairing your phone:** in DAXMobile choose "I'm the owner", enter the gateway address and paste the master key. The app immediately swaps it for its own device key and forgets the master key. You get a notification whenever an owner device is paired.
- **Seeing it:** on the server, `grep DAX_API_TOKEN .env` (or open `.env` in an editor). Keep a copy in your password manager.
- **Lost phone:** from another signed-in device, Settings › Signed-in devices › Sign out. Or on the server: `docker compose exec gateway python -m app.admin devices`, then `... app.admin signout <id>`, or `... app.admin signout-owner` to sign out every owner device. An admin you've given "Can sign out my devices in an emergency" can also do it from their phone, and you're alerted.
- **Key leaked?** `docker compose exec gateway python -m app.admin new-master-key`, put the new key in `.env`, then `docker compose up -d`. Devices that already have their own key keep working.

### DAX Sentry (unknown USB devices and network cables)

Install the agent from `sentry/` on each server, computer and laptop (see `sentry/README.md`). Unknown
or denied devices raise a critical alert; an agent that stops reporting for 5 minutes does too. Keep the
device database in Systems › Sentry. Optional per-machine blocking switches off unapproved USB devices.

### Backups

Every night at `BACKUP_TIME` the gateway writes `dax-gateway-YYYYMMDD-HHMMSS.tar.gz` to `/backups` (keeps `BACKUP_KEEP`), and raises an alert if it fails. The owner can also run one from Systems › Health. To restore: stop the container, extract a backup into the `dax-data` volume, start it again.

### Errands and passing stores

DAX notes errands from conversations ("pick up the prescription") with the `note_errand` tool. Phones ask `GET /api/places/watch` which kinds of places matter, and report `POST /api/places/nearby` when passing one. DAX decides whether that's worth a notification (at most once every 3 hours per kind of place) and puts it in that person's Inbox.

### "Delete my data"

Anyone except the owner can ask for their data to be deleted from Settings. Their access ends immediately; their inbox, lists, errands and presence are kept for 180 days and then removed (their activity entries stay, renamed "Former member"). The owner can put a hold on the deletion (for example for legal reasons) or cancel it from People & Access.

**Lists.** DAX creates and keeps lists itself (groceries, projects, packing) with the `get_lists`, `create_list`, `add_list_items` and `update_list_items` tools, and you see and edit them in Inbox → Lists. Items DAX only *suspects* you need are added as suggestions for you to approve. A list can have a place (grocery stores, pharmacies, hardware stores…); the phone reminds you when you pass one and that list has items left, even while the server is offline.

**Push alerts now.** Until the app has native push, install the ntfy iOS app and subscribe to the topic in `NTFY_URL`.

## 2. Build the app (no Mac needed)

Every push touching `ios/` compiles the app on GitHub's macOS runners (**Actions → iOS → Build**).

To get it on your iPhone through TestFlight, set up once:

1. **App Store Connect → Apps → +**: create an iOS app with bundle ID `com.nodedynamics.DAXMobile` (register it under *Certificates, Identifiers & Profiles → Identifiers* first if it isn't offered).
2. **App Store Connect → Users and Access → Integrations → App Store Connect API**: create a team key with the **Admin** role (cloud signing needs it). Download the `.p8` file.
3. In this repo, **Settings → Secrets and variables → Actions**:
   - Variable `DAX_TEAM_ID`: your 10-character Team ID (developer.apple.com → Membership)
   - Secret `ASC_KEY_ID`: the key ID
   - Secret `ASC_ISSUER_ID`: the issuer ID shown above the keys list
   - Secret `ASC_KEY_P8`: the full contents of the `.p8` file
4. Run **Actions → iOS → Run workflow**. The build appears in TestFlight after Apple finishes processing (usually 5–15 minutes). Install the TestFlight app on your iPhone and add yourself as an internal tester.

## 3. Pair the phone

Open DAXMobile, unlock with Face ID, and enter the gateway address (e.g. `dax-gateway.tailnet.ts.net`) and `DAX_API_TOKEN`. The token is kept in the iPhone Keychain.

## Status

| Area | State |
|---|---|
| Face ID lock, pairing, Keychain token | Built |
| Proxmox nodes and guests, Uptime Kuma monitors | Built |
| Alerts (Kuma webhook → app + ntfy) | Built |
| Ask DAX (Llama, infrastructure tools, location + calendar context) | Built |
| Home Assistant: House tab, device control, Ask DAX actions with confirmation | Built |
| Permissions & Privacy centre | Rebuilt from recovered code with iOS 17 APIs |
| Frigate, alarm (EnvisaLink via HA), native push (APNs), voice | Next |
