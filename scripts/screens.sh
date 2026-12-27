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
go() {   # name, seconds, arguments
  local n=$1 w=$2; shift 2
  xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo "$@"
  sleep "$w"; xcrun simctl io "$UDID" screenshot "screens/$n.png"
}
xcrun simctl location "$UDID" set 52.08899,5.16457 || true
xcrun simctl ui "$UDID" appearance dark
for look in dark light; do
  xcrun simctl ui "$UDID" appearance $look
  xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -screen streets -appearance $look -satellite $([ $look = dark ] && echo YES || echo NO) -mapLabels None -span 600 -film 40
  sleep 35
  xcrun simctl io "$UDID" screenshot "screens/still-$look.png"
  xcrun simctl io "$UDID" recordVideo --codec h264 --force "screens/film-$look.mov" & P=$!
  sleep 45; kill -INT $P; wait $P || true
done
for span in 1500 200 4000 20000; do go "sat-$span" 35 -screen streets -appearance dark -satellite YES -mapLabels None -span "$span"; done
go "speed" 35 -screen streets -appearance dark -satellite YES -mapLabels None -span 1500 -lineColour "By speed"
go "layers" 20 -screen streets -appearance dark -satellite YES -layers 2
for l in None Some All "Most visited streets"; do
  n=${l%% *}; go "names-$n" 35 -screen streets -appearance dark -satellite YES -mapLabels "$l" -span 3000
  go "names-panel-$n" 15 -screen streets -appearance dark -satellite YES -mapLabels "$l" -layers 2
done
go "names-panel-None-map" 15 -screen streets -appearance light -satellite NO -mapLabels None -layers 2
go "layers-light" 20 -screen streets -appearance light -satellite NO -layers 2 -lineColour "By age"
go "layers-half" 20 -screen streets -appearance light -satellite NO -layers 1
go "age" 35 -screen streets -appearance light -satellite NO -mapLabels None -span 1500 -lineColour "By age"
go "settings-lines-dark" 10 -screen settings -appearance dark -scroll lines
D() { xcrun simctl spawn "$UDID" defaults write app.lifepath.LifePath "$1" -float "$2"; }
for w in "0.4 0.4" "0.8 0.8" "0.8 5.0" "0.4 5.0" "5.0 5.0"; do
  set -- $w; D lineWidth "$1"; D lineWidthOften "$2"
  go "thick-$1-$2" 25 -screen streets -appearance light -satellite NO -mapLabels None -span 1500
  go "slider-$1-$2" 8 -screen settings -appearance light -scroll lines
done
xcrun simctl spawn "$UDID" defaults delete app.lifepath.LifePath lineWidth || true
xcrun simctl spawn "$UDID" defaults delete app.lifepath.LifePath lineWidthOften || true
go "settings" 10 -screen settings -appearance light
go "settings-lines" 10 -screen settings -appearance light -scroll lines
go "settings-map" 10 -screen settings -appearance dark -scroll map
go "settings-data" 10 -screen settings -appearance light -scroll data
go "settings-end" 10 -screen settings -appearance light -scroll end
ls -la ~/Library/Logs/DiagnosticReports | grep -i lifepath > screens/crashes.txt 2>&1 || true
