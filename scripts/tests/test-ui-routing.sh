#!/usr/bin/env bash
# Tests for the lane choice in `scripts/test.sh --ui` (VM when there is one, local otherwise) with stub tart and
# xcodebuild (the PATH holds no project generator: the projects are checked in, ADR 0011).
# Run: scripts/tests/test-ui-routing.sh
set -uo pipefail
# XCSLOT_DISABLE=1 (set in run): this test checks routing, not queueing, and its PATH has no swift for the shim to
# build xcslot with. Queueing is covered by test-vm.sh and test-xcslot-shim.sh.

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
script="$here/../test.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
mkdir -p "$work/bin"

cat > "$work/tart" << 'STUB'
#!/usr/bin/env bash
echo "tart $*" >> "$STUB_LOG"
case "$1" in
  list) [[ -n "${STUB_NO_IMAGE:-}" ]] || echo "local  percolator-golden  140 GB 85 GB 1 minute ago stopped" ;;
  exec) shift; [[ "$1" == -i ]] && { cat > /dev/null; shift; }
    [[ "$2" == xcodebuild ]] && echo "Xcode 27.2"
    [[ "$2" == bash ]] && echo "Executed 1 tests, with 0 failures" ;;
  run) exec sleep 30 ;;
esac
exit 0
STUB
# The VM lane's host build leaves an .xctestrun in PERCOLATOR_VM_DERIVED; -version matches the stub guest's.
cat > "$work/bin/xcodebuild" << 'STUB'
#!/usr/bin/env bash
[[ "$1" == -version ]] && { echo "Xcode 27.2"; exit 0; }
echo "xcodebuild $*" >> "$STUB_LOG"
[[ "$1" == build-for-testing ]] && mkdir -p "$PERCOLATOR_VM_DERIVED/Build/Products" && touch "$PERCOLATOR_VM_DERIVED/Build/Products/P.xctestrun"
exit 0
STUB
chmod +x "$work/tart" "$work/bin/"*

run() { # run [env assignments...]; sets $status, leaves the stub calls in $work/log and the output in $work/out
  : > "$work/log"
  env -u CI PATH="$work/bin:/usr/bin:/bin" STUB_LOG="$work/log" TART="$work/tart" XCSLOT_DISABLE=1 \
    PERCOLATOR_VM_RESULTS="$work/results" PERCOLATOR_VM_DERIVED="$work/derived" PERCOLATOR_VM_POLL=0.1 PERCOLATOR_VM_BOOT_TIMEOUT=5 "$@" \
    "$script" --ui -only-testing:PercolatorMacUITests/HarnessTests > "$work/out" 2>&1
  status=$?
}

check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out"; fi
}
ran_vm() { grep -q '^tart clone' "$work/log"; }
ran_local() { grep -q '^xcodebuild test-without-building' "$work/log"; }

run env
ran_vm && ! ran_local; check "auto: the VM runs when tart and the image exist" $?

run env STUB_NO_IMAGE=1
ran_local && ! ran_vm; check "auto: no image falls back to the local lane" $?
grep -q 'take over the screen' "$work/out"; check "the local fallback says so" $?

run env TART="$work/nowhere"
ran_local && ! ran_vm; check "auto: no tart falls back to the local lane" $?

run env CI=1
ran_local && ! ran_vm; check "auto: CI runs locally even with a VM" $?

run env PERCOLATOR_UI=local PERCOLATOR_ALLOW_LOCAL=1
ran_local && ! ran_vm; check "local: forces the local lane" $?
! grep -q 'take over the screen' "$work/out"; check "an explicit local choice doesn't nag" $?

run env PERCOLATOR_UI=vm
ran_vm && ! ran_local; check "vm: forces the VM lane" $?

run env PERCOLATOR_UI=vm STUB_NO_IMAGE=1
check "vm: without an image fails with 6, not a local run" $((status == 6 ? 0 : 1))
! ran_local; check "vm: without an image never falls back" $?

run env PERCOLATOR_UI_IN_VM=1
ran_local && ! grep -q '^tart' "$work/log"; check "inside the VM the run is local and never routes again" $?

run env STUB_NO_IMAGE=1 PERCOLATOR_UI=local PERCOLATOR_ALLOW_LOCAL=1
grep -q '^xcodebuild test.*-only-testing:PercolatorMacUITests/HarnessTests' "$work/log"; check "arguments reach xcodebuild on the local lane" $?

echo
if ((failures)); then echo "$failures failed"; exit 1; fi
echo "all passed"
