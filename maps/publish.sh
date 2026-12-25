#!/usr/bin/env bash
# Puts a checked map (folder with index.json and the file it names) in the release `maps`. Phones read index.json first, so it changes
# last: until then, and when anything here fails, they keep getting the map that was live.
set -euo pipefail
cd "$1"
field() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["regions"][0][sys.argv[2]])' "$1" "$2"; }
names() { gh release view maps --json assets --jq '.assets[].name'; }
id() { gh api "repos/$GH_REPO/releases/tags/maps" --jq ".assets[] | select(.name == \"$1\") | .id"; }

file=$(field index.json file)
echo "$(field index.json sha256)  $file" | sha256sum -c

gh release view maps > /dev/null 2>&1 || gh release create maps --latest=false --title "Maps" \
  --notes "Maps that LifePath downloads by itself. Map data © OpenStreetMap contributors, available under the Open Database License (https://www.openstreetmap.org/copyright)."

live=""
have=$(names)
if grep -qx index.json <<< "$have"; then
  gh release download maps -p index.json -D live
  live=$(field live/index.json file)
  if [ "$live" = "$file" ]; then echo "::notice::$file is already live, nothing to do"; exit 0; fi
fi

gh release upload maps "$file" --clobber   # clobber: a run that stopped halfway may have left one that nobody uses yet
gh release download maps -p "$file" -D back
cmp "$file" "back/$file"

# Uploaded under another name and renamed, so index.json is away for a moment only, not for an upload that may fail.
cp index.json index.new.json
gh release upload maps index.new.json --clobber
old=$(id index.json) new=$(id index.new.json)
[ -n "$new" ]
if [ -n "$old" ]; then gh api -X DELETE "repos/$GH_REPO/releases/assets/$old"; fi
for wait in 0 2 5 10 30; do
  sleep "$wait"
  if gh api -X PATCH "repos/$GH_REPO/releases/assets/$new" -f name=index.json > /dev/null; then renamed=1; break; fi
done
[ -n "${renamed:-}" ] || gh release upload maps index.json --clobber
echo "::notice::$file is live"

# The map before this one stays for phones that are downloading it now; older ones go.
for name in $(names | grep -E '^nl-.*\.sqlite$'); do
  if [ "$name" != "$file" ] && [ "$name" != "$live" ]; then gh release delete-asset maps "$name" --yes; fi
done
