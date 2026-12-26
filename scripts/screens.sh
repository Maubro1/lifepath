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
<<<<<<< HEAD
go() {   # name, seconds, arguments
  local n=$1 w=$2; shift 2
  xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo "$@"
  sleep "$w"; xcrun simctl io "$UDID" screenshot "screens/$n.png"
}
xcrun simctl location "$UDID" set 52.08899,5.16457 || true
xcrun simctl ui "$UDID" appearance dark
for look in dark light; do
  xcrun simctl ui "$UDID" appearance $look
  xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -screen streets -appearance $look -satellite $([ $look = dark ] && echo YES || echo NO) -mapLabels Few -span 600 -film 40
  sleep 35
  xcrun simctl io "$UDID" screenshot "screens/still-$look.png"
  xcrun simctl io "$UDID" recordVideo --codec h264 --force "screens/film-$look.mov" & P=$!
  sleep 45; kill -INT $P; wait $P || true
done
for span in 1500 200 4000 20000; do go "sat-$span" 35 -screen streets -appearance dark -satellite YES -mapLabels Few -span "$span"; done
go "speed" 35 -screen streets -appearance dark -satellite YES -mapLabels Few -span 1500 -lineColour "By speed"
go "layers" 20 -screen streets -appearance dark -satellite YES -layers 2
go "settings-lines" 10 -screen settings -appearance light -scroll lines
ls -la ~/Library/Logs/DiagnosticReports | grep -i lifepath > screens/crashes.txt 2>&1 || true
=======
WAIT=15; if [ "$(uname -m)" = x86_64 ]; then WAIT=60; fi   # an Intel Mac draws the map far slower
for appearance in light dark; do
  xcrun simctl ui "$UDID" appearance "$appearance"
  for screen in ${SCREENS:-streets fog heat you day settings}; do
    xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -screen "$screen" -appearance "$appearance"
    sleep "$WAIT"   # map tiles load over the network
    xcrun simctl io "$UDID" screenshot "screens/$screen-$appearance.png"
  done
done
# Look variants side by side: heat 1-4, fog 1-3, in both appearances.
for appearance in light dark; do
  xcrun simctl ui "$UDID" appearance "$appearance"
  for v in ${HEAT_VARIANTS:-}; do
    xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -screen heat -variant "$v" -appearance "$appearance"
    sleep "$WAIT"
    xcrun simctl io "$UDID" screenshot "screens/heat-v$v-$appearance.png"
  done
  # Lines coloured by speed (the stored choice, passed as a launch argument).
  xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -screen streets -appearance "$appearance" -lineColour "By speed"
  sleep "$WAIT"
  xcrun simctl io "$UDID" screenshot "screens/speed-$appearance.png"
  # The layers panel with the top-speed choice, trips of 40 km/h and over hidden.
  xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -screen streets -appearance "$appearance" -lineColour "By speed" -showFastTrips NO -layers 1
  sleep "$WAIT"
  xcrun simctl io "$UDID" screenshot "screens/layers-speed-$appearance.png"
  # Every label Apple's map has, all lines equally thick; then the whole layers panel.
  xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -screen streets -appearance "$appearance" -mapLabels All
  sleep "$WAIT"
  xcrun simctl io "$UDID" screenshot "screens/labels-$appearance.png"
  xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -screen streets -appearance "$appearance" -mapLabels Some -layers 2
  sleep "$WAIT"
  xcrun simctl io "$UDID" screenshot "screens/layers-all-$appearance.png"
  # The live breakdown while old trips are redone, opened.
  xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -screen streets -appearance "$appearance" -progress 1
  sleep "$WAIT"
  xcrun simctl io "$UDID" screenshot "screens/progress-$appearance.png"
  # The same card as it first appears, closed.
  xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -screen streets -appearance "$appearance" -progress 2
  sleep "$WAIT"
  xcrun simctl io "$UDID" screenshot "screens/progress-closed-$appearance.png"
  # The lower parts of Settings, and the preview of a restore.
  for part in data map lines end; do
    xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -screen settings -appearance "$appearance" -scroll "$part"
    sleep 6
    xcrun simctl io "$UDID" screenshot "screens/settings-$part-$appearance.png"
  done
  for map in downloading ready failed offer; do
    xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -screen settings -appearance "$appearance" -scroll map -map "$map"
    sleep 6
    xcrun simctl io "$UDID" screenshot "screens/settings-map-$map-$appearance.png"
  done
  xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -screen settings -appearance "$appearance" -scroll data -restore 1
  sleep 8
  xcrun simctl io "$UDID" screenshot "screens/restore-$appearance.png"
  # Lines by age, with the layers panel's age bar.
  xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -screen streets -appearance "$appearance" -lineColour "By age" -layers 1
  sleep "$WAIT"
  xcrun simctl io "$UDID" screenshot "screens/layers-age-$appearance.png"
  for v in ${FOG_VARIANTS:-}; do
    xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -screen fog -variant "$v" -appearance "$appearance"
    sleep "$WAIT"
    xcrun simctl io "$UDID" screenshot "screens/fog-v$v-$appearance.png"
  done
done
ls -l screens
>>>>>>> work-next
