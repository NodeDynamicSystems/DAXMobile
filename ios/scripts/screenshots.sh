#!/bin/bash
# Boots an iPhone simulator, runs DAXMobile in demo mode and screenshots each screen.
# Usage: scripts/screenshots.sh <path to DAXMobile.app> <output dir>
set -euo pipefail
APP="$1"
OUT="$2"
BUNDLE_ID=com.nodedynamics.DAXMobile
mkdir -p "$OUT"

# Newest iOS runtime and an iPhone "Pro" (not Max) device type from it.
read -r RUNTIME DEVTYPE NAME < <(xcrun simctl list -j runtimes | python3 -c '
import json, sys
rts = [r for r in json.load(sys.stdin)["runtimes"] if r["platform"] == "iOS" and r["isAvailable"]]
rt = sorted(rts, key=lambda r: [int(x) for x in r["version"].split(".")])[-1]
types = [d for d in rt["supportedDeviceTypes"] if d["productFamily"] == "iPhone"]
pick = [d for d in types if d["name"].endswith(" Pro")] or types
d = pick[-1]
print(rt["identifier"], d["identifier"], d["name"].replace(" ", "_"))
')
echo "Using $NAME on $RUNTIME"
UDID=$(xcrun simctl create DAXShots "$DEVTYPE" "$RUNTIME")
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" -b > /dev/null
xcrun simctl ui "$UDID" appearance dark
xcrun simctl status_bar "$UDID" override --time "9:41" --dataNetwork 5g --wifiMode active --wifiBars 3 \
  --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
xcrun simctl install "$UDID" "$APP"

shot() {
  local name="$1"; shift
  xcrun simctl terminate "$UDID" "$BUNDLE_ID" > /dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE_ID" -DAXDemo YES "$@" > /dev/null
  sleep 7
  xcrun simctl io "$UDID" screenshot --type=png "$OUT/$name.png" > /dev/null
  echo "captured $name"
}

# The first launch is slow (dyld cache, fonts); warm it up.
xcrun simctl launch "$UDID" "$BUNDLE_ID" -DAXDemo YES > /dev/null; sleep 8

shot 01-lock         -DAXScreen lock
shot 02-overview     -DAXTab 0
shot 03-house        -DAXTab 1
shot 04-cameras      -DAXTab 1 -DAXScreen cameras
shot 05-lists        -DAXTab 3 -DAXScreen lists
shot 05b-list        -DAXScreen list
shot 06-ask-dax      -DAXTab 2
shot 07-history      -DAXScreen history
shot 08-voice        -DAXScreen voice
shot 09-inbox        -DAXTab 3
shot 09b-alerts      -DAXTab 3 -DAXScreen alerts
shot 10-briefing     -DAXScreen briefing
shot 11-links        -DAXTab 4
shot 12-servers      -DAXTab 4 -DAXScreen servers
shot 13-health       -DAXTab 4 -DAXScreen health
shot 14-settings     -DAXScreen settings
shot 15-people       -DAXScreen people
shot 16-person       -DAXScreen person
shot 17-routines     -DAXScreen routines
shot 17b-invite      -DAXScreen invite
shot 17c-as-alex     -DAXTab 0 -DAXViewAs alex
shot 17d-as-sam      -DAXTab 0 -DAXViewAs sam
shot 17e-alex-inbox  -DAXTab 3 -DAXViewAs alex
shot 17f-alex-list   -DAXScreen list -DAXViewAs alex
shot 17g-sam-inbox   -DAXTab 3 -DAXViewAs sam
shot 20-activity     -DAXScreen activity
shot 21-offline      -DAXTab 0 -DAXOffline YES
shot 22-leaving      -DAXScreen leaving
shot 23-connect      -DAXScreen connect
shot 24-jordan-people -DAXScreen people -DAXViewAs jordan
shot 25-devices      -DAXScreen devices
shot 26-sentry       -DAXTab 4 -DAXScreen sentry
shot 18-permissions  -DAXScreen permissions
shot 19-pairing      -DAXScreen pairing

xcrun simctl shutdown "$UDID" || true
xcrun simctl delete "$UDID" || true

# ---- Apple Watch ----
WATCH_APP="$(dirname "$APP")/../Debug-watchsimulator/DAXWatch.app"
if [ -d "$WATCH_APP" ]; then
  read -r WRUNTIME WDEVTYPE < <(xcrun simctl list -j runtimes | python3 -c '
import json, sys
rts = [r for r in json.load(sys.stdin)["runtimes"] if r["platform"] == "watchOS" and r["isAvailable"]]
rt = sorted(rts, key=lambda r: [int(x) for x in r["version"].split(".")])[-1]
types = [d for d in rt["supportedDeviceTypes"] if "Ultra" not in d["name"]]
d = types[-1]
print(rt["identifier"], d["identifier"])
') || true
  if [ -n "${WRUNTIME:-}" ]; then
    WUDID=$(xcrun simctl create DAXWatchShots "$WDEVTYPE" "$WRUNTIME")
    xcrun simctl boot "$WUDID"
    xcrun simctl bootstatus "$WUDID" -b > /dev/null
    xcrun simctl install "$WUDID" "$WATCH_APP"
    WID=com.nodedynamics.DAXMobile.watchkitapp
    xcrun simctl launch "$WUDID" "$WID" -DAXDemo YES > /dev/null; sleep 8
    for page in 0 1 2 3 4; do
      xcrun simctl terminate "$WUDID" "$WID" > /dev/null 2>&1 || true
      xcrun simctl launch "$WUDID" "$WID" -DAXDemo YES -DAXPage $page > /dev/null
      sleep 7
      xcrun simctl io "$WUDID" screenshot --type=png "$OUT/watch-$page.png" > /dev/null
      echo "captured watch-$page"
    done
    xcrun simctl shutdown "$WUDID" || true
    xcrun simctl delete "$WUDID" || true
  fi
else
  echo "No watch app at $WATCH_APP"
fi

# ---- iPad ----
read -r PRUNTIME PDEVTYPE < <(xcrun simctl list -j runtimes | python3 -c '
import json, sys
rts = [r for r in json.load(sys.stdin)["runtimes"] if r["platform"] == "iOS" and r["isAvailable"]]
rt = sorted(rts, key=lambda r: [int(x) for x in r["version"].split(".")])[-1]
types = [d for d in rt["supportedDeviceTypes"] if d["productFamily"] == "iPad" and "Pro" in d["name"] and "11" in d["name"]]
types = types or [d for d in rt["supportedDeviceTypes"] if d["productFamily"] == "iPad"]
print(rt["identifier"], types[-1]["identifier"])
') || true
if [ -n "${PRUNTIME:-}" ]; then
  PUDID=$(xcrun simctl create DAXiPadShots "$PDEVTYPE" "$PRUNTIME")
  xcrun simctl boot "$PUDID"
  xcrun simctl bootstatus "$PUDID" -b > /dev/null
  xcrun simctl ui "$PUDID" appearance dark
  xcrun simctl install "$PUDID" "$APP"
  xcrun simctl launch "$PUDID" "$BUNDLE_ID" -DAXDemo YES > /dev/null; sleep 8
  for tab in 0 1 4; do
    xcrun simctl terminate "$PUDID" "$BUNDLE_ID" > /dev/null 2>&1 || true
    xcrun simctl launch "$PUDID" "$BUNDLE_ID" -DAXDemo YES -DAXTab $tab > /dev/null
    sleep 7
    xcrun simctl io "$PUDID" screenshot --type=png "$OUT/ipad-$tab.png" > /dev/null
    echo "captured ipad-$tab"
  done
  xcrun simctl shutdown "$PUDID" || true
  xcrun simctl delete "$PUDID" || true
fi
