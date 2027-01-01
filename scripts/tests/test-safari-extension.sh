#!/usr/bin/env bash
# Tests scripts/safari-extension.sh (#1710): what it puts into the Safari extension's Resources.
# Run: scripts/tests/test-safari-extension.sh
set -uo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
script="$here/../safari-extension.sh"
work=$(mktemp -d "${TMPDIR:-/tmp}/safari-extension-tests.XXXXXX")
trap 'rm -rf "$work"' EXIT
failures=0
check() { if [[ $2 -eq 0 ]]; then echo "ok: $1"; else echo "FAIL: $1"; failures=$((failures + 1)); fi; }
field() { plutil -extract "$2" raw -o - "$1/manifest.json"; }

"$script" release 27.1 "$work/a" && "$script" debug 27.1.2 "$work/b"; check "assembles both" $?
[[ "$(cd "$work/a" && find . -type f | LC_ALL=C sort | tr '\n' ' ')" == \
  "./background.js ./content.js ./github.js ./icons/128.png ./icons/48.png ./manifest.json ./section.js " ]]
check "holds the scripts, icons and manifest, nothing else" $?
cmp -s "$work/a/background.js" "$here/../../helpers/safari-extension/background.js"; check "with Safari's own background.js" $?
! grep -q '__' "$work/a/manifest.json"; check "no placeholder is left" $?
[[ "$(field "$work/a" name)" == Percolator && "$(field "$work/b" name)" == "Percolator Dev" && "$(field "$work/b" version)" == 27.1.2 ]]
check "named and numbered by build" $?
touch "$work/a/Assets.car"; "$script" release 27.1 "$work/a" && [[ -e "$work/a/Assets.car" ]]; check "leaves what Xcode put there" $?
! "$script" release "27.1 beta" "$work/c" 2> /dev/null && [[ ! -e "$work/c" ]]; check "refuses what is no version" $?
"$script" nightly 27.1 "$work/c" 2> /dev/null; [[ $? -eq 64 ]]; check "refuses an unknown build" $?
echo "$failures failures"
[[ $failures -eq 0 ]]
