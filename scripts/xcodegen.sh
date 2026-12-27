#!/bin/bash
# Makes the Xcode project. Homebrew has no ready-made XcodeGen for Intel Macs and compiled it for 5 to 10 minutes each time.
set -euo pipefail
dir=$(mktemp -d)
curl -fsSL --retry 5 --retry-all-errors -o "$dir/x.zip" https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip
echo "85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b  $dir/x.zip" | shasum -a 256 -c -
unzip -q "$dir/x.zip" -d "$dir"
"$dir/xcodegen/bin/xcodegen" generate
