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
WAIT=20; if [ "$(uname -m)" = x86_64 ]; then WAIT=60; fi
for appearance in light dark; do
  xcrun simctl ui "$UDID" appearance "$appearance"
  shot() { xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -appearance "$appearance" "${@:2}"; sleep "${SECS:-25}"; xcrun simctl io "$UDID" screenshot "screens/$1-$appearance.png"; }
  SECS="$WAIT" shot explore -screen explore
  shot surprise -screen explore -surprise 1
  shot side -screen explore -lens 1
  shot dark -screen explore -lens 2
  shot walk -screen explore -page walk
  shot ways -screen explore -page ways
  shot walking -screen explore -walk 1
  shot walked -screen explore -walk 1 -done 1
  shot town -screen streets -town 1
  shot nearly -screen streets -town 1 -kind 1
  shot corner1 -screen streets -town 1 -kind 2
  shot spots -screen streets -whiteSpots YES
  shot spot -screen streets -whiteSpots YES -spot 1
  shot place -screen streets -pin 1
  shot months -screen sleep -months 1
  shot outside -screen outside
  shot outday -screen outside -pick 12 -days 40
  shot outhour -screen outside -hour 17 -byMonth 1
  shot edges -screen edges
  shot corner -screen edges -corner 1
  shot pull -screen edges -pull 1
  shot far -screen edges -all 1
  shot you -screen you
  xcrun simctl ui "$UDID" content_size accessibility-extra-large; shot outhuge -screen outside; shot edgeshuge -screen edges; shot explorehuge -screen explore; shot walkhuge -screen explore -page walk
  xcrun simctl ui "$UDID" content_size large
done
ls -l screens
