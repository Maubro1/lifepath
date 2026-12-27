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
for a in light dark; do
  xcrun simctl ui "$UDID" appearance $a
  open -screen settings -appearance $a; sleep 25; shot top-$a
  for at in data map end; do open -screen settings -appearance $a -scroll $at; sleep 25; shot $at-$a; done
  for w in export delete place city; do open -screen settings -appearance $a -sheet $w; sleep 25; shot $w-$a; done
  open -screen settings -appearance $a -scroll data -restore 1; sleep 35; shot restore-$a
  open -screen you -appearance $a -little 1; sleep 30; shot you-$a
  open -screen you -appearance $a -districts 1; sleep 30; shot you-open-$a
  open -screen day -appearance $a; sleep 35; shot day-$a
  open -screen settings -appearance $a -scroll lines; sleep 25; shot rec-$a
  open -screen streets -sheet dates -appearance $a; sleep 25; shot dates-$a
  for p in 0 2 4; do open -sheet welcome -page $p -appearance $a; sleep 20; shot welcome$p-$a; done
  for p in 1 2; do open -screen streets -progress $p -appearance $a; sleep 30; shot progress$p-$a; done
  open -screen streets -layers 2 -appearance $a; sleep 30; shot layers-$a
  open -screen streets -area 2 -appearance $a; sleep 35; shot lit-$a
done
xcrun simctl ui "$UDID" content_size accessibility-large
open -screen settings -appearance light -scroll data; sleep 25; shot data-large
open -screen settings -appearance light -sheet place; sleep 25; shot place-large
open -screen you -appearance light; sleep 25; shot you-large
open -sheet welcome -page 4 -appearance light; sleep 20; shot welcome-large
ls -la ~/Library/Logs/DiagnosticReports | grep -i lifepath > screens/crashes.txt 2>&1 || true
