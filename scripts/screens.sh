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
  -derivedDataPath build/sim CODE_SIGNING_ALLOWED=NO 2>&1 | tail -5
APP=$(find build/sim/Build/Products -maxdepth 3 -name LifePath.app | head -1)
xcrun simctl boot "$UDID" || true
xcrun simctl bootstatus "$UDID" -b
xcrun simctl install "$UDID" "$APP"
xcrun simctl privacy "$UDID" grant location-always app.lifepath.LifePath || true
xcrun simctl location "$UDID" set 52.0880,5.1660 || true
xcrun simctl status_bar "$UDID" override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
mkdir -p screens
xcrun simctl location "$UDID" set 52.08899,5.16457 || true
A=app.lifepath.LifePath
shot() { xcrun simctl io "$UDID" screenshot --type jpeg "screens/$1.jpg"; }
xcrun simctl ui "$UDID" appearance light
xcrun simctl launch --terminate-running-process "$UDID" $A -demo -screen streets -appearance light -satellite NO -mapLabels None; sleep 60; shot none-0
for i in 1 2 3 4; do   # away and back, never swiped away
  xcrun simctl launch "$UDID" com.apple.mobilesafari; sleep 12
  xcrun simctl launch "$UDID" $A; sleep 3; shot none-$i-early; sleep 12; shot none-$i
done
n=0; for l in "Most visited streets" "Some" "All"; do n=$((n+1))
  xcrun simctl launch --terminate-running-process "$UDID" $A -demo -screen streets -appearance light -satellite NO -mapLabels "$l"; sleep 40; shot labels-$n
done
for l in None Some; do
  xcrun simctl launch --terminate-running-process "$UDID" $A -demo -screen streets -appearance light -satellite NO -mapLabels $l -layers 2; sleep 35; shot layers-$l
done
xcrun simctl ui "$UDID" appearance dark
for l in None Some; do
  xcrun simctl launch --terminate-running-process "$UDID" $A -demo -screen streets -appearance dark -satellite NO -mapLabels $l; sleep 35; shot dark-$l
done
xcrun simctl launch --terminate-running-process "$UDID" $A -demo -screen streets -appearance dark -satellite YES -mapLabels Some; sleep 35; shot photo-Some
ls -la ~/Library/Logs/DiagnosticReports | grep -i lifepath > screens/crashes.txt 2>&1 || true
