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

**Device database** (Systems › Sentry › Devices): every device is **Approved** or **Denied**, either on
one machine or on all machines (handy for your own keyboard, YubiKey or USB drive). Tap an alert to
approve or deny what was plugged in. A deny always alerts, even in learning mode.

**Blocking** (per machine, off by default): DAX tells the agent to switch off denied USB devices, and
with "Block unknown USB" on, anything not approved. Turn it on only after learning, so your own
keyboard and mouse are approved first. Network cables can't be blocked this way; they always alert.

Limits: an agent sees what its own machine sees. Someone unplugging one of your cables and plugging
their laptop into the same switch port looks like a short link drop; the Omada integration (new
devices on the network) covers that. Physical case opening is covered by iDRAC's chassis intrusion
sensor on the PowerEdge servers (planned).
