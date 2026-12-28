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
open -screen settings -appearance light; sleep 40   # the first start after installing is slow
for a in light dark; do
  xcrun simctl ui "$UDID" appearance $a
  open -screen settings -appearance $a -scroll data; sleep 25; shot data-$a
  open -screen settings -appearance $a -scroll arrow; sleep 15; shot arrow-$a
  open -screen settings -appearance $a -backups list; sleep 15; shot backups-$a
  open -screen settings -appearance $a -backups list -folder cloud -drive on; sleep 25; shot cloud-$a
  open -screen settings -appearance $a -backups trash; sleep 15; shot trash-$a
  open -screen settings -appearance $a; sleep 15; shot settings-$a
  open -screen settings -appearance $a -scroll map; sleep 15; shot map-$a
  open -screen settings -appearance $a -scroll end; sleep 15; shot end-$a
  open -screen you -appearance $a -districts 1; sleep 25; shot you-$a
done
open -screen settings -appearance dark -scroll arrow -showsIndicator NO; sleep 15; shot arrow-off
open -screen settings -appearance dark -scroll data -autoBackup NO; sleep 15; shot data-off
xcrun simctl ui "$UDID" appearance light
for w in export delete; do open -screen settings -appearance light -scroll data -sheet $w; sleep 20; shot $w; done
open -screen settings -appearance light -scroll data -restore 1; sleep 30; shot restore
xcrun simctl ui "$UDID" content_size accessibility-large
open -screen settings -appearance light -scroll data; sleep 15; shot data-huge
open -screen settings -appearance light -backups list; sleep 15; shot backups-huge
xcrun simctl ui "$UDID" content_size extra-large
open -screen settings -backups list -selftest 1; 
D=$(xcrun simctl get_app_container "$UDID" app.lifepath.LifePath data)
for i in $(seq 30); do sleep 10; grep -q done "$D/Documents/selftest.txt" 2>/dev/null && break; done
cp "$D/Documents/selftest.txt" screens/ || echo "no result" > screens/selftest.txt
shot after-selftest
ls -la ~/Library/Logs/DiagnosticReports | grep -i lifepath > screens/crashes.txt 2>&1 || true
