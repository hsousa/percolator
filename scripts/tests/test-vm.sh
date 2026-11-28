#!/usr/bin/env bash
# Tests for scripts/test-vm.sh (and its use of scripts/retention.sh) against a stub `tart` (no VM, no tokens).
# Run: scripts/tests/test-vm.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
script="$here/../test-vm.sh"
work=$(mktemp -d)
failures=0
# The real queue runs here: the Mac's real memory pressure must not serialise its concurrent runs (#685).
export XCSLOT_MEMORY_PRESSURE=normal

# The stub logs every call; STUB_EXIT is the guest test run's status, STUB_PASSED the count xcodebuild would report,
# STUB_HOLD seconds the guest run takes (to overlap runs).
cat > "$work/tart" << 'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
case "$1" in
  list) [[ -n "${STUB_NO_IMAGE:-}" ]] || echo "local  percolator-golden  140 GB 85 GB 1 minute ago stopped"; for c in ${STUB_CLONES:-}; do echo "local  $c  140 GB 85 GB 1 minute ago stopped"; done
    # STUB_LIST_HOOK runs (once) on the third list call = the clone sweep's (image check before and after the re-exec
    # are the first two), simulating another run that is admitted and clones right after the list is read.
    if [[ -n "${STUB_LIST_HOOK:-}" ]]; then
      echo x >> "$STUB_LOG.lists"
      [[ $(wc -l < "$STUB_LOG.lists") -eq 3 ]] && "$STUB_LIST_HOOK"
    fi ;;
  run) exec sleep 60 ;;
  exec)
    shift
    [[ "$1" == -i ]] && { cat > /dev/null; shift; }
    case "$2" in
      true) exit "${STUB_BOOT_EXIT:-0}" ;;
      xcodebuild) printf '%s\nBuild version 27B52\n' "${STUB_GUEST_XCODE:-Xcode 27.2}" ;;
      bash)
        # STUB_STATUS (the xcslot shim): the queue as the guest tests see it, into $STUB_LOG.status.
        [[ -n "${STUB_STATUS:-}" ]] && "$STUB_STATUS" status --json > "$STUB_LOG.status" 2> /dev/null
        echo "start $$" >> "$STUB_ORDER"; sleep "${STUB_HOLD:-0}"; if [[ -n "${STUB_GATE:-}" ]]; then for _ in $(seq 1 600); do [[ -e "$STUB_GATE" ]] && break; sleep 0.1; done; fi; echo "end $$" >> "$STUB_ORDER"
        [[ -n "${STUB_SAY:-}" ]] && echo "$STUB_SAY"
        echo "Test Suite All tests passed. Executed ${STUB_PASSED:-3} tests, with 0 failures"; exit "${STUB_EXIT:-0}" ;;
    esac ;;
esac
exit 0
STUB
chmod +x "$work/tart"
# This Mac's xcodebuild: `-version` prints Xcode 27.2; the host build (logged as `host-build <args>`) leaves an
# .xctestrun in its -derivedDataPath and exits STUB_BUILD_EXIT.
mkdir -p "$work/bin"
cat > "$work/bin/xcodebuild" << 'STUB'
#!/usr/bin/env bash
[[ "$1" == -version ]] && { printf 'Xcode 27.2\nBuild version 27B52\n'; exit 0; }
echo "host-build $*" >> "$STUB_LOG"
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  [[ "${args[i]}" == -derivedDataPath ]] && { mkdir -p "${args[i + 1]}/Build/Products/Debug"; touch "${args[i + 1]}/Build/Products/Percolator_macosx27.2-arm64.xctestrun"; }
done
exit "${STUB_BUILD_EXIT:-0}"
STUB
chmod +x "$work/bin/xcodebuild"

holders=()
trap 'kill ${holders[@]+"${holders[@]}"} 2> /dev/null; rm -rf "$work"' EXIT

# The real shim and queue, in a throwaway XCSLOT_HOME (the first run builds xcslot; may take a while).
vm_env=(TART="$work/tart" STUB_LOG="$work/log" STUB_ORDER="$work/order" XCSLOT_HOME="$work/slots" XCSLOT_VM_IMAGES_DIR="$work/vm-images"
  PERCOLATOR_VM_RESULTS="$work/results" PERCOLATOR_VM_DERIVED="$work/derived" PERCOLATOR_VM_POLL=0.1
  PERCOLATOR_VM_BOOT_TIMEOUT=5 PATH="$work/bin:$PATH")

run() { # run env [assignments...] [-- script args...]; sets $status
  local assignments=() arguments=()
  while [[ $# -gt 0 && "$1" != -- ]]; do assignments+=("$1"); shift; done
  [[ $# -gt 0 ]] && { shift; arguments=("$@"); }
  env "${vm_env[@]}" "${assignments[@]}" "$script" ${arguments[@]+"${arguments[@]}"} > "$work/out" 2>&1
  status=$?
}

wait_ticket() { # the shim may rebuild xcslot first, so wait (bounded) until a background job has queued
  local i
  for ((i = 0; i < 100; i++)); do [[ $(tickets) -gt 0 ]] && return 0; sleep 0.2; done
}

tickets() { find "$work/slots" -path '*/pools/*/tickets/*.json' 2> /dev/null | wc -l | tr -d ' '; }

check() { # check <description> <condition-status>
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out"; fi
}

reset() { rm -rf "$work/slots" "$work/results" "$work/derived" "$work/log"* "$work/order"; : > "$work/log"; : > "$work/order"; }

reset; run env
check "a passing run exits 0" $((status == 0 ? 0 : 1))
grep -q '^delete percolator-run-vm1' "$work/log"; check "the clone is deleted" $?
[[ $(tickets) == 0 ]]; check "the slot is released" $?
grep -q '^clone percolator-golden percolator-run-vm1' "$work/log"; check "the clone comes from the golden image" $?

reset; run env STUB_EXIT=1
check "a failing run exits 1" $((status == 1 ? 0 : 1))
grep -q '^delete percolator-run-vm1' "$work/log"; check "a failing run still deletes the clone" $?
[[ $(tickets) == 0 ]]; check "a failing run still releases the slot" $?

reset; run env STUB_PASSED=0
check "a green run with zero tests exits 3" $((status == 3 ? 0 : 1))

# #882: xcodebuild relaunches a crashed app host and still exits 0 when the relaunch passes.
reset; run env STUB_SAY="Restarting after unexpected exit, crash, or test timeout in A/b(); summary will include totals from previous launches."
check "a green run with a relaunched test host exits 1" $((status == 1 ? 0 : 1))
grep -q 'error: test-vm.sh: the test host crashed and was relaunched' "$work/out"; check "a relaunch says so" $?

reset; run env STUB_NO_IMAGE=1
check "a missing golden image exits 6 without cloning" $((status == 6 ? 0 : 1))
! grep -q '^clone' "$work/log"; check "a missing image takes no slot and clones nothing" $?

reset; run env PERCOLATOR_VM_MAX_RUN=2x
check "an invalid PERCOLATOR_VM_MAX_RUN exits 2" $((status == 2 ? 0 : 1))
! grep -q '^clone' "$work/log" && [[ $(tickets) == 0 ]] && grep -q "PERCOLATOR_VM_MAX_RUN='2x' is not a duration" "$work/out"
check "an invalid PERCOLATOR_VM_MAX_RUN takes no slot and clones nothing" $?

reset; run env PERCOLATOR_VM_MAX_RUN=90m
check "a valid PERCOLATOR_VM_MAX_RUN runs" $((status == 0 ? 0 : 1))

reset; run env STUB_BOOT_EXIT=1
check "a VM that never boots exits 5" $((status == 5 ? 0 : 1))
grep -q '^delete percolator-run-vm1' "$work/log"; check "a failed boot still deletes the clone" $?
[[ $(tickets) == 0 ]]; check "a failed boot still releases the slot" $?

reset; run env PERCOLATOR_VM_KEEP=1
! sed -n '/^exec -i/,$p' "$work/log" | grep -q '^delete'; check "KEEP does not delete the clone after the run" $?
grep -q '^rename percolator-run-vm1 percolator-keep-vm1$' "$work/log"; check "KEEP renames the clone out of the sweep pattern" $?
grep -q 'percolator-keep-vm1' "$work/out"; check "KEEP prints the new name" $?

reset; run env STUB_CLONES="percolator-keep-7 percolator-other"
! grep -q '^delete percolator-keep-7' "$work/log" && ! grep -q '^delete percolator-other' "$work/log"; check "the sweep leaves kept and foreign clones alone" $?

reset
env XCSLOT_HOME="$work/slots" XCSLOT_VM_BUDGET=1 "$here/../xcslot" run --pool vm --label busy-holder -- sleep 60 > /dev/null 2>&1 &
holders+=($!)
wait_ticket
[[ $(tickets) -gt 0 ]]; check "a running holder has a ticket (positive control)" $?
run env XCSLOT_VM_BUDGET=1 XCSLOT_MAX_WAIT=1
check "a busy vm pool times out with 75" $((status == 75 ? 0 : 1))
! grep -q '^clone' "$work/log"; check "a run that got no slot clones nothing" $?
kill "${holders[@]}" 2> /dev/null; wait "${holders[@]}" 2> /dev/null; holders=()

# #684: the host builds (ad-hoc signed, own DerivedData) before any vm seat; the guest only runs the built tests, at
# this worktree's own path; while they run the queue holds no xcode ticket.
repo_root=$(cd "$here/../.." && pwd)
reset; run env STUB_STATUS="$here/../xcslot"
check "#684 run passes" $((status == 0 ? 0 : 1))
grep -q "^host-build build-for-testing -project $repo_root/apps/mac/Percolator.xcodeproj -scheme Percolator -destination platform=macOS -derivedDataPath $work/derived -skipPackagePluginValidation CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= -jobs [0-9]*\$" "$work/log"
check "the host builds the app and UI tests for testing, ad-hoc signed, in its own DerivedData, with its jobs share" $?
[[ $(grep -n -m1 '^host-build' "$work/log" | cut -d: -f1) -lt $(grep -n -m1 '^clone ' "$work/log" | cut -d: -f1) ]]
check "the host build comes before the clone" $?
grep -q "^exec percolator-run-vm1 sudo -n sh -c .* guest-dir $repo_root\$" "$work/log" \
  && grep -q "^exec percolator-run-vm1 sudo -n sh -c .* guest-dir $work/derived/Build\$" "$work/log"
check "the worktree and the products land at their host paths in the guest" $?
grep -q "^ test-vm $repo_root $work/derived/Build/Products/Percolator_macosx27.2-arm64.xctestrun -only-testing:PercolatorMacUITests\$" "$work/log"
check "the guest runs test-without-building from the host's .xctestrun, the UI tests by default" $?
jq -e '[.pools[] | select(.name == "xcode") | .running[]] | length == 0' "$work/log.status" > /dev/null \
  && jq -e '[.pools[] | select(.name == "tests") | .running[] | select(.label == "ui vm")] | length == 1' "$work/log.status" > /dev/null \
  && jq -e '[.pools[] | select(.name == "vm") | .running[]] | length == 1' "$work/log.status" > /dev/null
check "while the guest tests run: a vm seat and a tests ticket, no xcode ticket" $?

reset; run env -- -only-testing:PercolatorMacUITests/SidebarUITests FOO=1 -test-iterations 2
grep -q '^host-build .* DEVELOPMENT_TEAM= FOO=1 -jobs' "$work/log" && ! grep -q '^host-build .*only-testing' "$work/log"
check "caller build settings go to the host build, test-only args don't" $?
grep -q " -only-testing:PercolatorMacUITests/SidebarUITests -test-iterations 2\$" "$work/log" && ! grep -q '^ test-vm .*FOO=1' "$work/log"
check "test-only args go to the guest run (a caller's -only-testing replaces the default), build settings don't" $?

reset; run env STUB_BUILD_EXIT=65
check "a failed host build exits with its status" $((status == 65 ? 0 : 1))
! grep -q '^clone' "$work/log" && [[ $(tickets) == 0 ]]; check "a failed host build takes no vm seat and clones nothing" $?

reset; run env STUB_GUEST_XCODE="Xcode 27.0"
check "a guest Xcode unlike this Mac's exits 7" $((status == 7 ? 0 : 1))
grep -q "the guest's Xcode (Xcode 27.0 Build version 27B52) is not this Mac's (Xcode 27.2 Build version 27B52)" "$work/out" \
  && ! grep -q '^exec percolator-run-vm1 bash' "$work/log"
check "a mismatched guest Xcode says so and runs no tests" $?
grep -q '^delete percolator-run-vm1' "$work/log" && [[ $(tickets) == 0 ]]; check "a mismatched guest Xcode still deletes the clone and frees the seat" $?

reset; run env XCSLOT_DISABLE=1
check "xcslot disabled: the run still passes" $((status == 0 ? 0 : 1))
[[ $(grep -c '^clone ' "$work/log") == 1 && $(grep -c '^host-build ' "$work/log") == 1 ]]; check "xcslot disabled: builds and runs once, no re-exec loop" $?
grep -q '^clone percolator-golden percolator-run-pid[0-9]' "$work/log"; check "xcslot disabled: the clone is named by pid" $?

# The vm run fails open (its pool dir is read-only, so enqueue throws): no vm ticket, so the clone is named by pid.
reset
mkdir -p "$work/slots/v1/pools/vm"
chmod 555 "$work/slots/v1/pools/vm"
run env
chmod 755 "$work/slots/v1/pools/vm"
check "vm fail-open: the run still passes" $((status == 0 ? 0 : 1))
[[ -z "$(find "$work/slots/v1/pools/vm" -name '*.json' 2> /dev/null)" ]]; check "vm fail-open: no vm ticket was taken (positive control)" $?
grep -q '^clone percolator-golden percolator-run-pid[0-9]' "$work/log"; check "vm fail-open: the clone is named by pid" $?

# Leftover clones: dead vm seq, dead legacy (xcode seq) name, a dead pid; kept: a live vm ticket's and a live legacy
# xcode ticket's.
reset
env XCSLOT_HOME="$work/slots" "$here/../xcslot" run --pool xcode --label clone-holder -- sleep 60 > /dev/null 2>&1 &
holders+=($!)
env XCSLOT_HOME="$work/slots" "$here/../xcslot" run --pool vm --label vm-holder -- sleep 60 > /dev/null 2>&1 &
holders+=($!)
wait_ticket
live_seq="" live_vm_seq=""
for _ in $(seq 1 100); do
  live_seq=$(XCSLOT_HOME="$work/slots" "$here/../xcslot" status --json --pool xcode 2> /dev/null | jq -r '.pools[0].running[0].seq // empty')
  live_vm_seq=$(XCSLOT_HOME="$work/slots" "$here/../xcslot" status --json --pool vm 2> /dev/null | jq -r '.pools[0].running[0].seq // empty')
  [[ -n "$live_seq" && -n "$live_vm_seq" ]] && break
  sleep 0.2
done
[[ "$live_seq" =~ ^[0-9]+$ && "$live_vm_seq" =~ ^[0-9]+$ ]]; check "the live holders' seqs are readable (positive control)" $?
run env STUB_CLONES="percolator-run-vm999 percolator-run-999 percolator-run-pid999999 percolator-run-vm$live_vm_seq percolator-run-$live_seq"
check "a run with leftover clones passes" $((status == 0 ? 0 : 1))
grep -q '^delete percolator-run-vm999$' "$work/log"; check "a clone whose vm ticket is gone is deleted" $?
! grep -q "^delete percolator-run-vm$live_vm_seq\$" "$work/log"; check "a clone with a live vm ticket is kept" $?
grep -q '^delete percolator-run-999$' "$work/log"; check "a clone named by a gone xcode seq (before #684) is deleted" $?
grep -q '^delete percolator-run-pid999999$' "$work/log"; check "a clone of a dead pid is deleted" $?
! grep -q "^delete percolator-run-$live_seq\$" "$work/log"; check "a clone named by a live xcode seq is kept" $?
kill "${holders[@]}" 2> /dev/null; wait "${holders[@]}" 2> /dev/null; holders=()

# Race: another run is admitted (and clones) right after the sweep read `tart list`. Its clone is in the list but its
# ticket did not exist yet; the sweep must read the tickets after the list, so it still sees it.
cat > "$work/hook.sh" << HOOK
#!/usr/bin/env bash
env -u XCSLOT_HELD -u XCSLOT_TICKET -u XCSLOT_POOL "$here/../xcslot" run --pool vm --label racer -- sleep 60 > /dev/null 2>&1 < /dev/null &
echo \$! > "$work/hook.pid"
for i in \$(seq 1 100); do
  seq_no=\$("$here/../xcslot" status --json --pool vm 2> /dev/null | jq -r '.pools[0].running[] | select(.label == "racer") | .seq')
  [[ -n "\$seq_no" ]] && break
  sleep 0.2
done
echo "\$seq_no" > "$work/hook.seq"
echo "local  percolator-run-vm\$seq_no  140 GB 85 GB 1 minute ago stopped"
HOOK
chmod +x "$work/hook.sh"
reset
run env STUB_LIST_HOOK="$work/hook.sh"
check "a run with a racing clone passes" $((status == 0 ? 0 : 1))
[[ "$(cat "$work/hook.seq" 2> /dev/null)" =~ ^[0-9]+$ ]]; check "the racer got a vm ticket during the sweep's list (positive control)" $?
! grep -q 'removing leftover' "$work/out"; check "a clone whose ticket was admitted after the list is kept" $?
kill "$(cat "$work/hook.pid" 2> /dev/null)" 2> /dev/null

reset
env "${vm_env[@]}" STUB_HOLD=1 XCSLOT_VM_BUDGET=1 "$script" > /dev/null 2>&1 &
first=$!
wait_ticket
env "${vm_env[@]}" STUB_HOLD=1 XCSLOT_VM_BUDGET=1 "$script" > /dev/null 2>&1 &
second=$!
wait "$first" "$second"
[[ $(awk '{print $1}' "$work/order" | tr '\n' ' ') == "start end start end " ]]; check "with one slot, two runs are serialised" $?

reset; rm -f "$work/gate"
env "${vm_env[@]}" STUB_GATE="$work/gate" XCSLOT_VM_BUDGET=2 "$script" > /dev/null 2>&1 &
first=$!
wait_ticket
env "${vm_env[@]}" STUB_GATE="$work/gate" XCSLOT_VM_BUDGET=2 "$script" > /dev/null 2>&1 &
second=$!
# Release both guests only once both have started (bounded, 30 s): the overlap is then independent of timing.
for _ in $(seq 1 300); do [[ $(grep -c "^start" "$work/order") -ge 2 ]] && break; sleep 0.1; done
touch "$work/gate"
wait "$first" "$second"
[[ $(awk '{print $1}' "$work/order" | tr '\n' ' ') == "start start end end " ]]; check "with two slots, two runs overlap" $?
[[ $(grep -c '^clone ' "$work/log") == 2 && $(grep '^clone ' "$work/log" | sort -u | wc -l | tr -d ' ') == 2 ]]; check "the overlapping runs use distinct clone names" $?

# jq missing: the sweep says so, deletes nothing, and the run completes. PATH = every /usr/bin and /bin tool except jq,
# plus the built xcslot (so the shim needs no swift).
xcslot_bin="$here/../../packages/PercolatorSlots/.build/shim/release/xcslot"
mkdir -p "$work/nojq"
for tool in /usr/bin/* /bin/*; do
  [[ "${tool##*/}" == jq ]] || ln -sf "$tool" "$work/nojq/${tool##*/}"
done
ln -sf "$xcslot_bin" "$work/nojq/xcslot"
ln -sf "$work/bin/xcodebuild" "$work/nojq/xcodebuild"
reset
run env PATH="$work/nojq" STUB_CLONES="percolator-run-999 percolator-run-pid999999"
check "jq missing: the run completes" $((status == 0 ? 0 : 1))
grep -q 'test-vm.sh: jq not found, skipping clone reclaim' "$work/out"; check "jq missing: says so" $?
! grep -q '^delete percolator-run-999$' "$work/log" && ! grep -q '^delete percolator-run-pid999999$' "$work/log"; check "jq missing: no leftover clone is deleted" $?
# A fresh shell: this one has jq hashed from the checks above.
! env PATH="$work/nojq" /bin/sh -c 'command -v jq' > /dev/null; check "jq missing: positive control (jq is not on the test PATH)" $?

# Waiting ticket kept: budget 3, A (weight 2) runs, B (weight 2, another worktree) waits; `prioritize` lets this run's
# weight-1 ticket jump ahead of B and be admitted while B still waits. B's clone must survive the sweep.
repo=$(cd "$here/../.." && pwd -P)
mkdir -p "$work/other-worktree"
reset
(cd "$work" && exec env XCSLOT_HOME="$work/slots" XCSLOT_BUDGET=3 "$here/../xcslot" run --pool xcode --weight 2 --label holder-a -- sleep 60 > /dev/null 2>&1) &
holders+=($!)
wait_ticket
(cd "$work/other-worktree" && exec env XCSLOT_HOME="$work/slots" XCSLOT_BUDGET=3 "$here/../xcslot" run --pool xcode --weight 2 --label waiter-b -- sleep 60 > /dev/null 2>&1) &
holders+=($!)
waiter_seq=""
for _ in $(seq 1 100); do
  waiter_seq=$(XCSLOT_HOME="$work/slots" XCSLOT_BUDGET=3 "$here/../xcslot" status --json --pool xcode 2> /dev/null | jq -r '.pools[0].waiting[] | select(.label == "waiter-b") | .seq')
  [[ -n "$waiter_seq" ]] && break
  sleep 0.2
done
[[ "$waiter_seq" =~ ^[0-9]+$ ]]; check "the waiter is queued (positive control)" $?
XCSLOT_HOME="$work/slots" "$here/../xcslot" prioritize "$repo" > /dev/null 2>&1; check "prioritize accepted" $?
cd "$repo" && run env XCSLOT_BUDGET=3 STUB_CLONES="percolator-run-$waiter_seq"
cd "$here" > /dev/null
check "a run admitted ahead of a waiting ticket passes" $((status == 0 ? 0 : 1))
! grep -q "^delete percolator-run-$waiter_seq\$" "$work/log"; check "a clone with a waiting ticket is kept" $?
kill "${holders[@]}" 2> /dev/null; wait "${holders[@]}" 2> /dev/null; holders=()

# #798 (scripts/retention.sh): a run leaves the newest PERCOLATOR_VM_RESULTS_KEEP result folders, however it ended.
seed_results() { reset; for n in 1 2 3 4 5 6; do mkdir -p "$work/results/2026010$n-101010-vm$n"; done; mkdir "$work/results/notes"; }
seed_results; run env
[[ $status -eq 0 && $(ls "$work/results" | wc -l) -eq 6 && ! -e "$work/results/20260101-101010-vm1" && ! -e "$work/results/20260102-101010-vm2" \
  && -d "$work/results/20260103-101010-vm3" && -d "$work/results/notes" ]] && ls "$work/results"/*/ui.log > /dev/null 2>&1
check "retention: the newest 5 result folders stay (this run's included), what is not a run too" $?
seed_results; run env STUB_EXIT=1 PERCOLATOR_VM_RESULTS_KEEP=1
[[ $status -eq 1 && $(ls "$work/results" | wc -l) -eq 2 ]] && ls "$work/results"/*/ui.log > /dev/null 2>&1
check "retention: a failing run still prunes, and keeps its own results" $?
# A run still in progress (its .running pid lives; here this test's) is never pruned; one whose pid died is.
seed_results
echo $$ > "$work/results/20260101-101010-vm1/.running"
echo 999999 > "$work/results/20260102-101010-vm2/.running"
run env PERCOLATOR_VM_RESULTS_KEEP=1
[[ $status -eq 0 && $(ls "$work/results" | wc -l) -eq 3 && -d "$work/results/20260101-101010-vm1" && ! -e "$work/results/20260102-101010-vm2" ]]
check "retention: another run's folder still in use stays, a dead run's goes" $?
[[ $(ls "$work/results"/*/.running | wc -l) -eq 1 ]]; check "retention: a finished run no longer marks its folder in use" $?
seed_results; run env STUB_BOOT_EXIT=1 PERCOLATOR_VM_RESULTS_KEEP=2
[[ $status -eq 5 && $(ls "$work/results" | wc -l) -eq 3 ]]
check "retention: a run that never booted prunes too" $?
seed_results; run env PERCOLATOR_VM_RESULTS_KEEP=many
[[ $status -eq 2 && $(ls "$work/results" | wc -l) -eq 7 ]] && ! grep -q '^clone' "$work/log" && grep -q "PERCOLATOR_VM_RESULTS_KEEP='many' is not a count" "$work/out"
check "retention: a bad PERCOLATOR_VM_RESULTS_KEEP exits 2, clones and removes nothing" $?

echo
if ((failures)); then echo "$failures failed"; exit 1; fi
echo "all passed"
