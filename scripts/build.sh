#!/usr/bin/env bash
# Build the Mac app (or, with --ios, the iOS app for the simulator).
#
# Usage:
#   scripts/build.sh              Debug ("Percolator Dev")
#   scripts/build.sh --release    Release ("Percolator")
#   scripts/build.sh --ios        iOS app (apps/ios) for generic/platform=iOS Simulator; --release works with it too
#   scripts/build.sh -quiet       extra args go to xcodebuild
#
# Pipe through xcsift: scripts/build.sh 2>&1 | xcsift -f toon -E
set -euo pipefail
export NO_COLOR=1
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)
configuration=Debug
# History weights (#687) key on the label: the iOS app build differs from test.sh's `build --ios` (build-for-testing),
# Release from Debug.
suffix=""
ios=0
args=()
for arg in "$@"; do
  case "$arg" in
    --release) configuration=Release suffix=" (release)" ;;
    --ios) ios=1 ;;
    *) args+=("$arg") ;;
  esac
done
"$root/scripts/remove-stale-pbxproj.sh" "$root"
if ((ios)); then
  exec "$root/scripts/xcslot" run --weight auto:1 --label "build app --ios$suffix" -- xcodebuild build \
    -project "$root/apps/ios/PercolatorCompanion.xcodeproj" \
    -scheme PercolatorCompanion \
    -configuration "$configuration" \
    -destination 'generic/platform=iOS Simulator' \
    -skipPackagePluginValidation \
    ${args[@]+"${args[@]}"}
fi
exec "$root/scripts/xcslot" run --weight auto:1 --label "build$suffix" -- xcodebuild build \
  -project "$root/apps/mac/Percolator.xcodeproj" \
  -scheme Percolator \
  -configuration "$configuration" \
  -destination 'platform=macOS' \
  -skipPackagePluginValidation \
  ${args[@]+"${args[@]}"}
