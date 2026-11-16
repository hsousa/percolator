#!/usr/bin/env bash
# Live check of xcslot's cold detection (#751) against real Xcode: the DerivedData folder xcslot computes for this
# checkout's Mac and iOS projects (undocumented `<Project>-<hash>` naming) is the one `xcodebuild -showBuildSettings`
# reports. Runs this checkout's xcslot (scripts/xcslot builds it when none is on PATH; a PATH one may predate
# `cold-state`). Run: scripts/tests/test-xcslot-cold.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
root=$(cd -- "$here/../.." &> /dev/null && pwd)
failures=0
command -v xcodebuild > /dev/null || { echo "skip: no xcodebuild"; exit 0; }

check() { # check <name> <actual> <expected>
  if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; failures=$((failures + 1)); fi
}

for project in apps/mac/Percolator.xcodeproj apps/ios/PercolatorCompanion.xcodeproj; do
  scheme=$(basename "$project" .xcodeproj)
  # PATH without any installed xcslot: the shim builds and runs this checkout's.
  state=$(cd "$root" && env -u XCSLOT_DERIVED_DATA_ROOT -u XCSLOT_BUILD_DIR PATH=/usr/bin:/bin "$root/scripts/xcslot" cold-state -- \
    xcodebuild build -project "$project" -scheme "$scheme")
  folder=${state#* }
  objroot=$(cd "$root" && xcodebuild -project "$project" -scheme "$scheme" -skipPackagePluginValidation -showBuildSettings 2> /dev/null \
    | awk -F' = ' '/^ +OBJROOT = /{print $2; exit}')
  check "$scheme: xcslot's DerivedData folder is Xcode's" "$folder/Build/Intermediates.noindex" "$objroot"
  [[ "$state" == cold\ * || "$state" == warm\ * ]]; check "$scheme: cold-state names a state" $? 0
done

echo
if ((failures)); then echo "$failures failed"; exit 1; fi
echo "all passed"
