#!/bin/bash
# Screenshots of every screen with your own diary. The repository is public, so the diary arrives locked (scripts/own.enc) and the pictures
# leave locked (screens/screens.enc); only the secret SCREENS_KEY opens them. Pictures never touch the folder that is published.
set -euo pipefail
[ -n "${SCREENS_KEY:-}" ] || { echo "::error::The secret SCREENS_KEY is missing"; exit 1; }
mkdir -p screens; WORK=$(mktemp -d); SHOTS="$WORK/shots"; mkdir "$SHOTS"
lock() { openssl enc "$@" -aes-256-cbc -pbkdf2 -iter 200000 -md sha256 -pass env:SCREENS_KEY; }
lock -d -in scripts/own.enc 2>/dev/null > "$WORK/own.xz" || { echo "::error::The key does not open the diary"; exit 1; }
python3 -c 'import lzma,shutil,sys; shutil.copyfileobj(lzma.open(sys.argv[1]), open(sys.argv[2],"wb"))' "$WORK/own.xz" "$WORK/own.sqlite"
finish() { sudo sntp -sS time.apple.com > /dev/null 2>&1 || true
  tar -cf - -C "$SHOTS" . | lock -salt > screens/screens.enc; echo "$(ls "$SHOTS" | wc -l) pictures locked"; rm -rf "$WORK"; }
trap finish EXIT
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
xcrun simctl status_bar "$UDID" override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
xcrun simctl location "$UDID" set "$(sqlite3 "$WORK/own.sqlite" "SELECT pinLat || ',' || pinLon FROM place WHERE pinLat IS NOT NULL ORDER BY totalSeconds DESC LIMIT 1")" > /dev/null 2>&1 || true
# The clock on the diary's last moment, or Today would be empty.
sudo systemsetup -setusingnetworktime off > /dev/null 2>&1 || true
sudo systemsetup -settimezone Europe/Amsterdam > /dev/null 2>&1 || true
sudo date "$(sqlite3 "$WORK/own.sqlite" "SELECT value FROM meta WHERE key = 'screensClock'")" > /dev/null 2>&1 || true
LONG=60; MAP=40; PAGE=12
open() { xcrun simctl launch --terminate-running-process "$UDID" app.lifepath.LifePath -demo -diary "$WORK/own.sqlite" "$@" > /dev/null; }
open -screen you || true; sleep 150   # the diary is unpacked once
shoot() { n=$1; w=$2; shift 2; for a in light dark; do
  xcrun simctl ui "$UDID" appearance "$a"
  open -appearance "$a" "$@" || continue
  sleep "$w"; xcrun simctl io "$UDID" screenshot "$SHOTS/$n-$a.png" > /dev/null 2>&1 || true; done; }
shoot side $LONG -screen explore -lens 1
shoot near $LONG -screen explore -lens 0
shoot before $LONG -screen explore -lens 2
shoot before-late $LONG -screen explore -lens 2 -leave 120
shoot round $LONG -screen explore -lens 0 -choose 1
shoot walk $LONG -screen explore -lens 0 -walk 1
shoot after $LONG -screen explore -lens 0 -walk 1 -done 1
shoot map $MAP -screen streets
shoot fog $MAP -screen fog
shoot heat $MAP -screen heat
shoot spots $LONG -screen streets -whiteSpots YES
shoot spot-card $LONG -screen streets -whiteSpots YES -spot 1
shoot town $MAP -screen streets -town 1
shoot place $MAP -screen streets -pin 1
shoot layers $MAP -screen streets -layers 1
shoot layers-all $MAP -screen streets -layers 2
shoot speed $MAP -screen streets -lineColour "By speed"
shoot labels $MAP -screen streets -mapLabels All
shoot updating $MAP -screen streets -progress 2
shoot updating-open $MAP -screen streets -progress 1
shoot day $MAP -screen day
shoot edges $MAP -screen edges
shoot you $PAGE -screen you
shoot you-little $PAGE -screen you -little 1 -districts 1
shoot outside $PAGE -screen outside
shoot outside-months $PAGE -screen outside -byMonth 1
shoot outside-picked $PAGE -screen outside -pick 3
shoot sleep $PAGE -screen sleep
shoot sleep-colours $PAGE -screen sleep -colours 1
shoot sleep-months $PAGE -screen sleep -months 1
shoot sleep-ask $PAGE -screen sleep -ask 1
shoot settings $PAGE -screen settings
for p in data map lines end; do shoot settings-$p $PAGE -screen settings -scroll $p; done
for m in downloading failed offer; do shoot settings-map-$m $PAGE -screen settings -scroll map -map $m; done
shoot backups $PAGE -screen settings -backups 1 -drive on
shoot trash $PAGE -screen settings -backups trash -drive on
shoot restore $PAGE -screen settings -scroll data -restore 1
