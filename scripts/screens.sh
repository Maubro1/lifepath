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
for look in dark light; do
  xcrun simctl ui "$UDID" appearance $look
  xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -screen streets -appearance $look -satellite $([ $look = dark ] && echo YES || echo NO) -mapLabels None -film 60
  sleep 50; xcrun simctl io "$UDID" screenshot "screens/still-$look.png"
  xcrun simctl io "$UDID" recordVideo --codec h264 --force "screens/film-$look.mov" & P=$!
  sleep 55; xcrun simctl io "$UDID" screenshot "screens/far-$look.png"; kill -INT $P; wait $P || true
done
xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -screen streets -appearance dark -satellite YES -mapLabels None -lineColour "By speed"
sleep 50; xcrun simctl io "$UDID" screenshot "screens/speed.png"
ls -la ~/Library/Logs/DiagnosticReports | grep -i lifepath > screens/crashes.txt 2>&1 || true
