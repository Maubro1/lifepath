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
shot() { xcrun simctl io "$UDID" screenshot "screens/$1.png"; }
open() { xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo "$@"; }
xcrun simctl ui "$UDID" content_size extra-large   # the size on the owner's phone
film() { xcrun simctl io "$UDID" recordVideo --codec h264 --force "screens/$1.mov" & P=$!; sleep $2; kill -INT $P; wait $P || true; }
xcrun simctl ui "$UDID" content_size extra-large   # the size on the owner's phone
xcrun simctl ui "$UDID" appearance dark
open -screen fog -appearance dark -film 60; sleep 50; shot fog-dark; film fog 40
open -screen streets -area 2 -appearance dark -film 45; sleep 38; shot area-dark; film area 14
open -screen fog -area 3 -satellite YES -appearance dark; sleep 45; shot area-fog-photo
for a in light dark; do
  xcrun simctl ui "$UDID" appearance $a
  open -screen you -appearance $a -districts 1; sleep 30; shot you-open-$a
  open -screen streets -progress 1 -appearance $a; sleep 30; shot progress1-$a
  open -screen streets -layers 2 -appearance $a; sleep 30; shot layers-$a
done
open -screen fog -appearance light; sleep 40; shot fog-light
xcrun simctl ui "$UDID" appearance light
for w in export delete place city; do open -screen settings -appearance light -sheet $w; sleep 25; shot $w; done
open -screen streets -sheet dates -appearance light; sleep 25; shot dates
for p in 0 4; do open -sheet welcome -page $p -appearance light; sleep 20; shot welcome$p; done
ls -la ~/Library/Logs/DiagnosticReports | grep -i lifepath > screens/crashes.txt 2>&1 || true
