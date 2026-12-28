#!/bin/bash
# Screenshots of every screen, light and dark, from the iOS Simulator with the app's demo data (CI, macOS).
set -euo pipefail
# The release build, like on the phone: unoptimised, one map tile took half a minute and the lines were missing from the screenshots.
UDID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devs = json.load(sys.stdin)["devices"]
phones = [d for rt, l in devs.items() if "iOS" in rt for d in l if d["name"].startswith("iPhone") and "Pro" in d["name"] and "Max" not in d["name"]]
print(sorted(phones, key=lambda d: d["name"])[-1]["udid"])')
echo "Simulator $UDID"
xcodebuild build -project LifePath.xcodeproj -scheme LifePath -configuration Release -sdk iphonesimulator -destination "id=$UDID" \
  -derivedDataPath build/sim CODE_SIGNING_ALLOWED=NO > build.log 2>&1 || {
  grep "error:" build.log | sort -u | head -10 | while read -r line; do echo "::error::$line"; done; exit 1; }
APP=$(find build/sim/Build/Products -maxdepth 3 -name LifePath.app | head -1)
xcrun simctl boot "$UDID" || true
xcrun simctl bootstatus "$UDID" -b
xcrun simctl install "$UDID" "$APP"
xcrun simctl privacy "$UDID" grant location-always app.lifepath.LifePath || true
xcrun simctl location "$UDID" set 52.0880,5.1660 || true
xcrun simctl status_bar "$UDID" override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
mkdir -p screens
WAIT=15; if [ "$(uname -m)" = x86_64 ]; then WAIT=60; fi   # an Intel Mac draws the map far slower
for appearance in light dark; do
  xcrun simctl ui "$UDID" appearance "$appearance"
  for screen in you day outside sleep edges; do
    xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -screen "$screen" -appearance "$appearance"
    sleep "$WAIT"   # map tiles load over the network
    xcrun simctl io "$UDID" screenshot "screens/$screen-$appearance.png"
  done
done
for appearance in light dark; do
  xcrun simctl ui "$UDID" appearance "$appearance"
  shot() { xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -appearance "$appearance" "${@:2}"; sleep 25; xcrun simctl io "$UDID" screenshot "screens/$1-$appearance.png"; }
  shot edges-all -screen edges -all 1
  shot you-habits -screen you -scroll habits
  shot pin -screen sleep -tap 1
  shot outside-days -screen outside -span 21
done
ls -l screens
