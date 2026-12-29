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
# One part of the app in one appearance per Mac: the branch name says which (whole-map-light-intel).
case "$GITHUB_REF_NAME" in *dark*) appearance=dark;; *) appearance=light;; esac
xcrun simctl ui "$UDID" appearance "$appearance"
shot() { # name, seconds, arguments
  xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -appearance "$appearance" "${@:3}" || true
  sleep "$2"; xcrun simctl io "$UDID" screenshot "screens/$1-$appearance.png" || true
}
M=40; P=15; if [ "$(uname -m)" = x86_64 ]; then M=60; P=25; fi
film() { # name, arguments; the recorder may hang while it closes its file, the pictures in it are whole
  xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -appearance light "${@:2}"; sleep 5
  xcrun simctl io "$UDID" recordVideo --codec h264 --force "screens/$1.mp4" & R=$!
  sleep 40; kill -INT $R; for i in $(seq 90); do kill -0 $R 2>/dev/null || break; sleep 1; done; kill -9 $R 2>/dev/null || true
}
case "$GITHUB_REF_NAME" in
*look*)
  shot warm $M -screen streets; rm -f screens/warm-*
  # Why no lines By speed: what is drawn, how long it takes, and the map after one, two and three minutes.
  for c in speed age; do
    xcrun simctl launch --console-pty --terminate-running-process "$UDID" app.lifepath.LifePath -demo -appearance "$appearance" -screen streets -log 1 -lineColour "By $c" > screens/log-$c.txt 2>&1 &
    for k in 1 2 3; do sleep 60; xcrun simctl io "$UDID" screenshot "screens/04-$c$k-$appearance.png" || true; done
  done
  shot 02-fogspots $M -screen fog -whiteSpots YES
  shot 14-minutes $M -screen explore -lens 0
  shot 19-ways $P -screen explore -page ways
  shot 59-export $P -screen settings -sheet export
  shot 60-delete $P -screen settings -sheet delete
  xcrun simctl ui "$UDID" content_size accessibility-extra-large
  shot 71-outside-large $P -screen outside
  shot 73-explore-large $M -screen explore
  shot 74-day-large $M -screen day;;
*film*)
  shot warm $M -screen streets; rm -f screens/warm-*
  film streets -screen streets -lag 1
  film fog -screen fog -lag 1;;
*map*)
  shot warm $M -screen streets; rm -f screens/warm-*
  shot 01-streets $M -screen streets
  shot 02-fog $M -screen fog
  shot 02-fogspots $M -screen fog -whiteSpots YES
  shot 03-heat $M -screen heat
  shot 04-speed $M -screen streets -lineColour "By speed"
  shot 05-layers $M -screen streets -layers 2
  shot 06-dates $M -screen streets -dates 1
  shot 07-working $M -screen streets -progress 1
  shot 08-spots $M -screen streets -whiteSpots YES
  shot 09-spot $M -screen streets -whiteSpots YES -spot 1
  shot 10-town $M -screen streets -town 1
  shot 11-nearly $M -screen streets -town 1 -kind 1
  shot 12-corner $M -screen streets -town 1 -kind 2
  shot 13-place $M -screen streets -pin 1
  shot 14-explore $M -screen explore
  shot 15-side $P -screen explore -lens 1
  shot 16-dark $P -screen explore -lens 2
  shot 17-surprise $P -screen explore -surprise 1
  shot 18-walk $P -screen explore -page walk
  shot 19-ways $P -screen explore -page ways
  shot 20-walking $P -screen explore -walk 1
  shot 21-walked $P -screen explore -walk 1 -done 1;;
*)
  shot warm $M -screen you; rm -f screens/warm-*
  shot 30-you $P -screen you
  shot 31-little $P -screen you -little 1
  shot 32-districts $P -screen you -districts 1
  shot 33-day $M -screen day
  shot 34-sleep $P -screen sleep
  shot 35-months $P -screen sleep -months 1
  shot 36-ask $M -screen sleep -ask 1
  shot 37-outside $P -screen outside
  shot 38-outday $P -screen outside -pick 12 -days 40
  shot 39-outhour $P -screen outside -hour 17 -byMonth 1
  shot 40-edges $P -screen edges
  shot 41-corner $P -screen edges -corner 1
  shot 42-pull $P -screen edges -pull 1
  shot 43-far $P -screen edges -all 1
  shot 50-settings $P -screen settings
  for part in data map lines end; do shot 51-settings-$part $P -screen settings -scroll $part; done
  shot 55-maps $P -screen settings -scroll map -map ready
  shot 56-backups $P -screen settings -backups 1 -drive on
  shot 57-trash $P -screen settings -backups trash
  shot 58-restore $P -screen settings -scroll data -restore 1
  shot 59-export $P -screen settings -sheet export
  shot 60-delete $P -screen settings -sheet delete
  shot 61-behind $P -screen settings -sheet behind
  xcrun simctl ui "$UDID" content_size accessibility-extra-large
  shot 70-you-large $P -screen you
  shot 71-outside-large $P -screen outside
  shot 72-edges-large $P -screen edges
  shot 73-explore-large $P -screen explore;;
esac
ls -l screens
