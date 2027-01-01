#!/usr/bin/env bash
# Tests scripts/chromium-extension.sh (#1709): what the assembled folder holds, its version and what it refuses to replace.
# Run: scripts/tests/test-chromium-extension.sh
set -uo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
script="$here/../chromium-extension.sh"
work=$(mktemp -d "${TMPDIR:-/tmp}/chromium-extension-tests.XXXXXX")
trap 'rm -rf "$work"' EXIT
failures=0
check() { if [[ $2 -eq 0 ]]; then echo "ok: $1"; else echo "FAIL: $1"; failures=$((failures + 1)); fi; }
field() { plutil -extract "$2" raw -o - "$1/manifest.json"; }

"$script" release 27.1 "$work/a" && "$script" debug 27.1 "$work/b"; check "assembles both" $?
[[ "$(cd "$work/a" && find . -type f | LC_ALL=C sort | tr '\n' ' ')" == \
  "./background.js ./content.js ./github.js ./icons/128.png ./icons/48.png ./manifest.json ./section.js " ]]
check "holds the scripts, icons and manifest, nothing else" $?
! grep -q '__' "$work/a/manifest.json"; check "no placeholder is left" $?
[[ "$(field "$work/a" name)" == Percolator && "$(field "$work/b" name)" == "Percolator Dev" ]]; check "named by build" $?
[[ "$(field "$work/a" key)" != "$(field "$work/b" key)" ]]; check "Debug and Release have their own key" $?
[[ "$(field "$work/a" version)" == 27.1 && "$(field "$work/a" version_name)" =~ ^27\.1\ \([0-9a-f]{8}\)$ ]]
check "the version ends in the files' hash" $?
before=$(field "$work/a" version_name)
touch "$work/a/old.js"
"$script" release 27.1 "$work/a" && [[ ! -e "$work/a/old.js" && "$(field "$work/a" version_name)" == "$before" ]]
check "replaces its own folder whole, same files same version" $?
mkdir "$work/mine" && touch "$work/mine/keep"
! "$script" release 27.1 "$work/mine" 2> /dev/null && [[ -e "$work/mine/keep" ]]; check "never replaces another folder" $?
! "$script" release "27.1 beta" "$work/c" 2> /dev/null && [[ ! -e "$work/c" ]]; check "refuses a version Chromium can't read" $?
"$script" nightly 27.1 "$work/c" 2> /dev/null; [[ $? -eq 64 ]]; check "refuses an unknown build" $?
echo "$failures failures"
[[ $failures -eq 0 ]]
