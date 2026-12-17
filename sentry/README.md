# DAX Sentry agents

Small watchers that tell DAX when a USB device is plugged in, or a network cable is connected,
on your servers, computers and laptops. DAX alerts you about anything it doesn't recognise, and
about any machine whose agent stops reporting.

1. In DAXMobile: **Systems › Sentry › Add machine**, name it (e.g. "R740"). Copy the key it shows (shown once).
2. Install the agent on that machine:
   - **Linux / Proxmox:** copy this folder over, then `sudo sh install-linux.sh https://YOUR-GATEWAY sentry_KEY`
   - **Windows:** copy this folder over, open PowerShell as Administrator, then
     `.\install-windows.ps1 -Gateway https://YOUR-GATEWAY -Key sentry_KEY`
3. The first report teaches DAX what's normally connected (learning mode). After that, anything new alerts you.

**Approve or deny from anywhere.** The decisions live in the database on your DAX server:
- **Phone:** tap the alert (Face ID), or Systems › Sentry.
- **Laptop:** open `https://YOUR-GATEWAY/console`. Sign in once with a key made on the server:
  `docker compose exec gateway python -m app.admin owner-device "Laptop"` (sign it out any time in Settings › Signed-in devices).
- **Server terminal:** `docker compose exec -it gateway python -m app.admin sentry` walks through waiting
  devices; also `sentry pending`, `sentry approve 1 [--all-machines] [note]`, `sentry deny 1 ...`, `sentry list`.

**Device database** (Systems › Sentry › Device database): every device is **Approved** or **Denied**, either on
one machine or on all machines (handy for your own keyboard, YubiKey or USB drive). Tap an alert to
approve or deny what was plugged in. A deny always alerts, even in learning mode.

**Blocking** (on by default, per machine): a USB device that isn't approved is switched off the moment
it's plugged in, and stays off until you decide on your phone. Approve it and it switches on within a
few seconds; deny it and it stays off (on every machine with blocking on). Learning approves what's
connected at install, so your keyboard and mouse keep working.

On Linux, new USB devices never get a chance to work before approval: the kernel keeps them off
until the agent switches them on. Approved devices are remembered on the machine, so they still
work if DAX is down. On Windows a device can be active for a few seconds before it's switched off.
If you ever lock yourself out of a server, use the iDRAC console (its virtual keyboard is approved
during learning) or turn blocking off from your phone. Network cables can't be blocked this
way; they always alert.

Limits: an agent sees what its own machine sees. Someone unplugging one of your cables and plugging
their laptop into the same switch port looks like a short link drop; the Omada integration (new
devices on the network) covers that. Physical case opening is covered by iDRAC's chassis intrusion
sensor on the PowerEdge servers (planned).
