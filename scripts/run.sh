#!/usr/bin/env bash
# Build the Debug Mac app ("Percolator Dev") from this checkout and launch it.
# A running Percolator Dev (any checkout) is quit first, so the new build is the one that opens.
#
# Usage:
#   scripts/run.sh            build (through xcslot) + launch
#   scripts/run.sh -quiet     extra args go to build.sh / xcodebuild
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)
bundle_id=com.butitworks.percolator.debug

if command -v xcsift > /dev/null; then
  "$root/scripts/build.sh" "$@" 2>&1 | xcsift -f toon -E
else
  "$root/scripts/build.sh" "$@"
fi

products=$(xcodebuild -project "$root/apps/mac/Percolator.xcodeproj" -scheme Percolator -configuration Debug \
  -destination 'platform=macOS' -showBuildSettings 2> /dev/null |
  awk -F' = ' '/ BUILT_PRODUCTS_DIR /{print $2; exit}')
app="$products/Percolator Dev.app"
[[ -d "$app" ]] || { echo "run.sh: built app not found at $app" >&2; exit 1; }

if osascript -e "application id \"$bundle_id\" is running" 2> /dev/null | grep -q true; then
  osascript -e "quit app id \"$bundle_id\""
  for _ in $(seq 50); do
    osascript -e "application id \"$bundle_id\" is running" | grep -q true || break
    sleep 0.2
  done
fi

open "$app"
echo "Launched $app"
