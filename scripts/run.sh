#!/usr/bin/env bash
# Build the Mac app from this checkout and launch it: Debug ("Percolator Dev") by default, Release ("Percolator") with --release.
# A running copy of the same flavor (any checkout) is quit first, so the new build is the one that opens.
#
# Usage:
#   scripts/run.sh            build Debug (queued by the xcslot shims) + launch
#   scripts/run.sh --release  build Release + launch (own bundle id, daemon label, ~/.percolator; runs beside Dev)
#   scripts/run.sh -quiet     extra args go to build.sh / xcodebuild
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)
configuration=Debug
app_name="Percolator Dev"
bundle_id=com.butitworks.percolator.debug
for arg in "$@"; do
  if [[ "$arg" == --release ]]; then
    configuration=Release
    app_name=Percolator
    bundle_id=com.butitworks.percolator
  fi
done

if command -v xcsift > /dev/null; then
  "$root/scripts/build.sh" "$@" 2>&1 | xcsift -f toon -E
else
  "$root/scripts/build.sh" "$@"
fi

products=$(xcodebuild -project "$root/apps/mac/Percolator.xcodeproj" -scheme Percolator -configuration "$configuration" \
  -destination 'platform=macOS' -showBuildSettings 2> /dev/null |
  awk -F' = ' '/ BUILT_PRODUCTS_DIR /{print $2; exit}')
app="$products/$app_name.app"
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
