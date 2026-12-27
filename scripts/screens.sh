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
A=app.lifepath.LifePath
for a in light dark; do
  xcrun simctl ui "$UDID" appearance $a
  xcrun simctl launch --terminate-running-process "$UDID" $A -demo -screen you -appearance $a; sleep 40; xcrun simctl io "$UDID" screenshot "screens/you-closed-$a.png"
  xcrun simctl launch --terminate-running-process "$UDID" $A -demo -screen you -appearance $a -districts 1; sleep 30; xcrun simctl io "$UDID" screenshot "screens/you-open-$a.png"
done
xcrun simctl ui "$UDID" content_size accessibility-large
xcrun simctl launch --terminate-running-process "$UDID" $A -demo -screen you -appearance light -districts 1; sleep 30; xcrun simctl io "$UDID" screenshot "screens/you-large.png"
ls -la ~/Library/Logs/DiagnosticReports | grep -i lifepath > screens/crashes.txt 2>&1 || true
