#!/usr/bin/env bash
# Tests scripts/remove-stale-pbxproj.sh against a scratch git repo. Run: scripts/tests/test-remove-stale-pbxproj.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
script="$here/../remove-stale-pbxproj.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
check() {
  if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); fi
}

repo="$work/repo"
mac="$repo/apps/mac/Percolator.xcodeproj"
ios="$repo/apps/ios/PercolatorCompanion.xcodeproj"
mkdir -p "$mac" "$ios"
git -C "$repo" init -q
touch "$mac/project.xcproj" "$ios/project.xcproj"

# Untracked pbxproj next to project.xcproj: removed, with a note.
touch "$mac/project.pbxproj" "$ios/project.pbxproj"
out=$("$script" "$repo" 2>&1)
check "exit 0" '[[ $? -eq 0 ]]'
check "stale mac pbxproj removed" '[[ ! -e "$mac/project.pbxproj" ]]'
check "stale ios pbxproj removed" '[[ ! -e "$ios/project.pbxproj" ]]'
check "names the removed file" '[[ "$out" == *"apps/mac/Percolator.xcodeproj/project.pbxproj"* ]]'
check "project.xcproj kept" '[[ -f "$mac/project.xcproj" && -f "$ios/project.xcproj" ]]'

# Tracked pbxproj: kept.
touch "$mac/project.pbxproj"
git -C "$repo" add apps/mac/Percolator.xcodeproj/project.pbxproj
"$script" "$repo" 2> /dev/null
check "tracked pbxproj kept" '[[ -f "$mac/project.pbxproj" ]]'

# pbxproj without project.xcproj: kept.
touch "$ios/project.pbxproj"
rm "$ios/project.xcproj"
"$script" "$repo" 2> /dev/null
check "pbxproj without xcproj kept" '[[ -f "$ios/project.pbxproj" ]]'

# Nothing to do: silent, exit 0.
out=$("$script" "$work" 2>&1)
check "no projects: exit 0, silent" '[[ $? -eq 0 && -z "$out" ]]'

((failures == 0)) && echo "all passed" || { echo "$failures failed"; exit 1; }
