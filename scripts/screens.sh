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
for l in "Most visited streets" All; do go "sat-${l%% *}" 45 -screen streets -appearance dark -satellite YES -mapLabels "$l" -span 1200; done
for span in 500 200; do go "sat-$span" 45 -screen streets -appearance dark -satellite YES -mapLabels Few -span "$span"; done
go "sat-20000" 40 -screen streets -appearance dark -satellite YES -mapLabels Few -span 20000
go "sat-mine-out" 45 -screen streets -appearance dark -satellite YES -mapLabels "Most visited streets" -span 4000
go "layers-mine" 25 -screen streets -appearance dark -satellite YES -mapLabels "Most visited streets" -layers 2
xcrun simctl ui "$UDID" appearance light
go "std-mine" 45 -screen streets -appearance light -satellite NO -mapLabels "Most visited streets" -span 1200
go "layers-std-mine" 25 -screen streets -appearance light -satellite NO -mapLabels "Most visited streets" -layers 2
ls -la ~/Library/Logs/DiagnosticReports | grep -i lifepath > screens/crashes.txt 2>&1 || true
