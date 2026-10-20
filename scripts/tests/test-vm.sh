#!/usr/bin/env bash
# Tests for scripts/test-vm.sh against a stub `tart` (no VM, no tokens). Run: scripts/tests/test-vm.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
script="$here/../test-vm.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

# The stub logs every call; STUB_EXIT is the guest test run's status, STUB_PASSED the count xcodebuild would report,
# STUB_HOLD seconds the guest run takes (to overlap runs).
cat > "$work/tart" << 'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
case "$1" in
  list) [[ -n "${STUB_NO_IMAGE:-}" ]] || echo "local  percolator-golden  140 GB 85 GB 1 minute ago stopped" ;;
  run) exec sleep 60 ;;
  exec)
    shift
    [[ "$1" == -i ]] && { cat > /dev/null; shift; }
    case "$2" in
      true) exit "${STUB_BOOT_EXIT:-0}" ;;
      bash)
        echo "start $$" >> "$STUB_ORDER"; sleep "${STUB_HOLD:-0}"; echo "end $$" >> "$STUB_ORDER"
        echo "Test Suite All tests passed. Executed ${STUB_PASSED:-3} tests, with 0 failures"; exit "${STUB_EXIT:-0}" ;;
    esac ;;
esac
exit 0
STUB
chmod +x "$work/tart"

run() { # run <name> [env assignments...] -- [args]; sets $status
  env TART="$work/tart" STUB_LOG="$work/log" STUB_ORDER="$work/order" \
    PERCOLATOR_VM_HOME="$work/home" PERCOLATOR_VM_RESULTS="$work/results" \
    PERCOLATOR_VM_POLL=0.1 PERCOLATOR_VM_BOOT_TIMEOUT=5 "$@" "$script" > "$work/out" 2>&1
  status=$?
}

check() { # check <description> <condition-status>
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out"; fi
}

reset() { rm -rf "$work/home" "$work/results" "$work/log" "$work/order"; : > "$work/log"; : > "$work/order"; }

reset; run env
check "a passing run exits 0" $((status == 0 ? 0 : 1))
grep -q '^delete percolator-run-1' "$work/log"; check "the clone is deleted" $?
[[ ! -d "$work/home/slots/1" ]]; check "the slot is released" $?
grep -q '^clone percolator-golden percolator-run-1' "$work/log"; check "the clone comes from the golden image" $?

reset; run env STUB_EXIT=1
check "a failing run exits 1" $((status == 1 ? 0 : 1))
grep -q '^delete percolator-run-1' "$work/log"; check "a failing run still deletes the clone" $?
[[ ! -d "$work/home/slots/1" ]]; check "a failing run still releases the slot" $?

reset; run env STUB_PASSED=0
check "a green run with zero tests exits 3" $((status == 3 ? 0 : 1))

reset; run env STUB_NO_IMAGE=1
check "a missing golden image exits 6 without cloning" $((status == 6 ? 0 : 1))
! grep -q '^clone' "$work/log"; check "a missing image takes no slot and clones nothing" $?

reset; run env STUB_BOOT_EXIT=1
check "a VM that never boots exits 5" $((status == 5 ? 0 : 1))
grep -q '^delete percolator-run-1' "$work/log"; check "a failed boot still deletes the clone" $?
[[ ! -d "$work/home/slots/1" ]]; check "a failed boot still releases the slot" $?

reset; run env PERCOLATOR_VM_KEEP=1
! sed -n '/^exec -i/,$p' "$work/log" | grep -q '^delete'; check "KEEP does not delete the clone after the run" $?

reset; mkdir -p "$work/home/slots/1"; printf 'pid=999999\nworktree=/gone\n' > "$work/home/slots/1/owner"
run env PERCOLATOR_VM_SLOTS=1 PERCOLATOR_VM_WAIT=2
check "a stale lock is reclaimed" $((status == 0 ? 0 : 1))

reset; mkdir -p "$work/home/slots/1"; printf 'pid=%s\nworktree=/busy\n' "$$" > "$work/home/slots/1/owner"
run env PERCOLATOR_VM_SLOTS=1 PERCOLATOR_VM_WAIT=1
check "a busy slot times out with 4" $((status == 4 ? 0 : 1))
grep -q '/busy' "$work/out"; check "the wait names the holder" $?
[[ -d "$work/home/slots/1" ]]; check "a live holder's lock is left alone" $?

reset
env TART="$work/tart" STUB_LOG="$work/log" STUB_ORDER="$work/order" STUB_HOLD=1 PERCOLATOR_VM_HOME="$work/home" \
  PERCOLATOR_VM_RESULTS="$work/results" PERCOLATOR_VM_POLL=0.1 PERCOLATOR_VM_SLOTS=1 "$script" > /dev/null 2>&1 &
first=$!
sleep 0.5
env TART="$work/tart" STUB_LOG="$work/log" STUB_ORDER="$work/order" PERCOLATOR_VM_HOME="$work/home" \
  PERCOLATOR_VM_RESULTS="$work/results" PERCOLATOR_VM_POLL=0.1 PERCOLATOR_VM_SLOTS=1 "$script" > /dev/null 2>&1 &
second=$!
wait "$first" "$second"
[[ $(awk '{print $1}' "$work/order" | tr '\n' ' ') == "start end start end " ]]; check "with one slot, two runs are serialised" $?

reset
env TART="$work/tart" STUB_LOG="$work/log" STUB_ORDER="$work/order" STUB_HOLD=1 PERCOLATOR_VM_HOME="$work/home" \
  PERCOLATOR_VM_RESULTS="$work/results" PERCOLATOR_VM_POLL=0.1 PERCOLATOR_VM_SLOTS=2 "$script" > /dev/null 2>&1 &
first=$!
sleep 0.5
env TART="$work/tart" STUB_LOG="$work/log" STUB_ORDER="$work/order" STUB_HOLD=1 PERCOLATOR_VM_HOME="$work/home" \
  PERCOLATOR_VM_RESULTS="$work/results" PERCOLATOR_VM_POLL=0.1 PERCOLATOR_VM_SLOTS=2 "$script" > /dev/null 2>&1 &
second=$!
wait "$first" "$second"
[[ $(awk '{print $1}' "$work/order" | tr '\n' ' ') == "start start end end " ]]; check "with two slots, two runs overlap" $?
grep -q 'percolator-run-2' "$work/log"; check "the second run uses slot 2" $?

echo
if ((failures)); then echo "$failures failed"; exit 1; fi
echo "all passed"
