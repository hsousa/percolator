#!/usr/bin/env bash
# Generate the Xcode project and build the Mac app.
#
# Usage:
#   scripts/build.sh              Debug ("Percolator Dev")
#   scripts/build.sh --release    Release ("Percolator")
#   scripts/build.sh -quiet       extra args go to xcodebuild
#
# Pipe through xcsift: scripts/build.sh 2>&1 | xcsift -f toon -E
set -euo pipefail
export NO_COLOR=1
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)
configuration=Debug
args=()
for arg in "$@"; do
  if [[ "$arg" == "--release" ]]; then configuration=Release; else args+=("$arg"); fi
done
(cd "$root/apps/mac" && xcodegen generate --spec project.yml --quiet)
exec "$root/scripts/xcslot" run --weight 1 --label "build" -- xcodebuild build \
  -project "$root/apps/mac/Percolator.xcodeproj" \
  -scheme Percolator \
  -configuration "$configuration" \
  -destination 'platform=macOS' \
  -skipPackagePluginValidation \
  ${args[@]+"${args[@]}"}
