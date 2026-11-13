#!/usr/bin/env bash
# Delete the XcodeGen-generated project.pbxproj a checkout from before ADR 0011 still holds next to the checked-in
# project.xcproj (it was gitignored, so pulling never removed it). With both in the bundle xcodebuild fails with
# "Unable to read project". A tracked project.pbxproj is never touched.
#
# Usage: scripts/remove-stale-pbxproj.sh [<repo root>]   (build.sh, test.sh, release.sh run it before xcodebuild)
set -euo pipefail
root=${1:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)}
for project in apps/mac/Percolator.xcodeproj apps/ios/PercolatorCompanion.xcodeproj; do
  stale="$root/$project/project.pbxproj"
  [[ -f "$stale" && -f "$root/$project/project.xcproj" ]] || continue
  git -C "$root" ls-files --error-unmatch "$project/project.pbxproj" &> /dev/null && continue
  rm -f "$stale"
  echo "Removed stale XcodeGen $project/project.pbxproj (ADR 0011: project.xcproj is the project)" >&2
done
