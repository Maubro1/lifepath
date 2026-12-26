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
for l in Few Some All; do go "sat-$l" 60 -screen streets -appearance dark -satellite YES -mapLabels "$l" -span 1200; done
go "sat-close" 60 -screen streets -appearance dark -satellite YES -mapLabels All -span 400
go "sat-city" 60 -screen streets -appearance dark -satellite YES -mapLabels Some -span 5000
go "sat-far" 60 -screen streets -appearance dark -satellite YES -mapLabels Some -span 60000
go "layers-sat" 30 -screen streets -appearance dark -satellite YES -mapLabels Some -layers 2
go "heat" 60 -screen streets -appearance dark -mapMode Heat -satellite NO -mapLabels Few -span 1500
xcrun simctl ui "$UDID" appearance light
go "std-some" 60 -screen streets -appearance light -satellite NO -mapLabels Some -span 1500
go "std-all" 60 -screen streets -appearance light -satellite NO -mapLabels All -span 1500
go "layers-std" 30 -screen streets -appearance light -satellite NO -mapLabels All -layers 2
go "you" 20 -screen you -appearance light
go "you-open" 20 -screen you -appearance light -little 1
D=$(xcrun simctl list devices available -j | python3 -c '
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
for span in 1500 800 400 150; do go "sat-$span" 60 -screen streets -appearance dark -satellite YES -span "$span"; done
go "sat-labels" 60 -screen streets -appearance dark -satellite YES -mapLabels All -span 1500
go "speed" 60 -screen streets -appearance dark -lineColour "By speed" -span 400
xcrun simctl ui "$UDID" appearance light
for span in 4000 1500 400; do go "light-$span" 60 -screen streets -appearance light -span "$span"; done
D=$(xcrun simctl get_app_container "$UDID" app.lifepath.LifePath data); cp "$D/Documents/views.txt" screens/ || true
ls -la ~/Library/Logs/DiagnosticReports | grep -i lifepath > screens/crashes.txt 2>&1 || true
