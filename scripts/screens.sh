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
shot() {   # name, appearance, wait, launch arguments
  local name=$1 look=$2 wait=$3; shift 3
  xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -appearance "$look" "$@"
  sleep "$wait"
  xcrun simctl io "$UDID" screenshot "screens/$name-$look.png"
}
for look in light dark; do
  xcrun simctl ui "$UDID" appearance "$look"
  shot backups $look 12 -screen settings -backups 1
  shot settings-data $look 8 -screen settings -scroll data
  shot settings-lines $look 8 -screen settings -scroll lines
  shot you $look 15 -screen you
  shot layers $look "$WAIT" -screen streets -layers 2
  shot explore $look "$WAIT" -screen explore
  shot thin $look "$WAIT" -screen streets -lineWidth 0.2 -lineWidthOften 0.2
  shot streets $look "$WAIT" -screen streets
  shot thin-thick $look "$WAIT" -screen streets -lineWidth 0.2 -lineWidthOften 2.45
done
ls -l screens
