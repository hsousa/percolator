#!/usr/bin/env bash
# Build the Mac app (or, with --ios, the iOS app for the simulator). Plain `xcodebuild`: the xcslot shims on PATH queue
# it (#1011).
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
ios=0
args=()
for arg in "$@"; do
  case "$arg" in
    --release) configuration=Release ;;
    --ios) ios=1 ;;
    *) args+=("$arg") ;;
  esac
done
"$root/scripts/remove-stale-pbxproj.sh" "$root"
if ((ios)); then
  exec xcodebuild build \
    -project "$root/apps/ios/PercolatorCompanion.xcodeproj" \
    -scheme PercolatorCompanion \
    -configuration "$configuration" \
    -destination 'generic/platform=iOS Simulator' \
    -skipPackagePluginValidation \
    ${args[@]+"${args[@]}"}
fi
exec xcodebuild build \
  -project "$root/apps/mac/Percolator.xcodeproj" \
  -scheme Percolator \
  -configuration "$configuration" \
  -destination 'platform=macOS' \
  -skipPackagePluginValidation \
  ${args[@]+"${args[@]}"}
