#!/usr/bin/env bash
# Tests for scripts/install-xcslot.sh. Run: scripts/tests/test-install-xcslot.sh
# Builds the real xcslot into packages/PercolatorSlots/.build/shim (first run may take a while); installs only into temp dirs.
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
installer="$here/../install-xcslot.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

check() { # check <description> <condition-status>
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out"; fi
}

install() { # install <args...>; sets $status, output in $work/out
  env HOME="$work/home" XCSLOT_INSTALL_DIR="$work/bin" XCSLOT_SHIMS_DIR="$work/shims" "$installer" "$@" > "$work/out" 2>&1
  status=$?
}

install
check "plain install succeeds" $((status == 0 ? 0 : 1))
[[ -x "$work/bin/xcslot" ]]; check "plain install puts xcslot in the install dir" $?
[[ ! -e "$work/shims" ]]; check "without --shims no shims dir is created" $?

install --bogus
check "an unknown argument is a usage error" $((status == 64 ? 0 : 1))

install --shims
check "--shims install succeeds" $((status == 0 ? 0 : 1))
for tool in xcodebuild swift xcrun; do
  [[ -x "$work/shims/$tool" ]]; check "$tool shim exists" $?
  sed -n 2p "$work/shims/$tool" | grep -q '^# xcslot-shim'; check "$tool shim is marked" $?
  grep -qF "$work/bin/xcslot" "$work/shims/$tool"; check "$tool shim points at the installed xcslot" $?
done

echo
if ((failures)); then echo "$failures failed"; exit 1; fi
echo "all passed"
