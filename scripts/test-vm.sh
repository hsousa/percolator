#!/usr/bin/env bash
# Run the Mac UI tests inside a throwaway clone of the golden Tart VM, so they never touch the
# host's screen, apps or ~/.percolator-dev and can run while the host is locked.
#
# Usage:
#   scripts/test-vm.sh -only-testing:PercolatorMacUITests/SidebarUITests 2>&1 | xcsift -f toon -E
#   scripts/test-vm.sh                       # the whole UI lane
# Everything goes to `scripts/test.sh --ui` in the guest. The output is the raw xcodebuild output, so pipe it
# through xcsift like the other scripts. `scripts/test.sh --ui` calls this script itself when the VM exists.
#
# Per run: queue for a slot (scripts/xcslot: pool `vm`, at most 2 VMs at once since Apple's license allows two macOS
# VMs per host, plus a pool `xcode` slot), clone the golden image, boot it headless, copy this worktree in, run the
# suite, copy the result bundle and log back, then stop and delete the clone. The golden image is never run. The slot
# is acquired before any timer starts. Exit status: the tests' own; 3 if the lane ran zero tests; 5 if the VM would
# not boot; 6 if tart or the golden image is missing; 75 if no slot freed in time; 124 if xcslot killed a hung run
# (its hang report is on this host, in the queue's hangs/ dir: both tickets are host xcslot runs); 2 if
# PERCOLATOR_VM_MAX_RUN is not a duration.
# Setup of the golden image: docs/ui-tests-vm.md.
#
# Environment (all optional):
#   XCSLOT_VM_BUDGET            concurrent VMs (default 2); XCSLOT_MAX_WAIT seconds to wait for a slot (default 3600);
#                               XCSLOT_HOME the queue (packages/PercolatorSlots/AGENTS.md)
#   PERCOLATOR_VM_MAX_RUN       run cap of the inner xcode ticket (clone, boot, copy-in, tests, results; default 3h;
#                               durations as xcslot: 90, 90s, 30m, 2h; 0 = no cap). `scripts/test.sh --ui` sets it from
#                               PERCOLATOR_TEST_MAX_RUN_UI / PERCOLATOR_TEST_MAX_RUN. The outer vm ticket's cap follows.
#   PERCOLATOR_VM_IMAGE         golden image name (default percolator-golden)
#   PERCOLATOR_VM_RESULTS       where results land (default <worktree>/.build/vm-results)
#   PERCOLATOR_VM_KEEP=1        stop the clone but don't delete it (debugging)
#   PERCOLATOR_VM_BOOT_TIMEOUT  seconds to wait for the guest agent (default 240)
#   PERCOLATOR_VM_POLL          seconds between boot polls (default 5)
#   TART                        the tart binary (default tart; tests stub it)
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)
tart=${TART:-tart}
image=${PERCOLATOR_VM_IMAGE:-percolator-golden}
results_root=${PERCOLATOR_VM_RESULTS:-$root/.build/vm-results}
boot_timeout=${PERCOLATOR_VM_BOOT_TIMEOUT:-240}
poll=${PERCOLATOR_VM_POLL:-5}
clone=""
vm_pid=""

log() { echo "[test-vm] $*" >&2; }

# seconds <duration>: xcslot duration (90, 90s, 30m, 2h) in seconds; fails on anything else.
seconds() {
  [[ "$1" =~ ^([0-9]+)([smh]?)$ ]] || return 1
  local n=$((10#${BASH_REMATCH[1]}))
  case ${BASH_REMATCH[2]} in m) n=$((n * 60)) ;; h) n=$((n * 3600)) ;; esac
  echo "$n"
}
max_run=${PERCOLATOR_VM_MAX_RUN:-3h}
if ! inner_cap=$(seconds "$max_run"); then
  log "PERCOLATOR_VM_MAX_RUN='$max_run' is not a duration (90, 90s, 30m, 2h; 0 = no cap)"
  exit 2
fi

if ! command -v "$tart" > /dev/null || ! "$tart" list 2> /dev/null | awk -v image="$image" '$1 == "local" && $2 == image { found = 1 } END { exit !found }'; then
  log "no '$image' VM image (or no tart) on this Mac; see docs/ui-tests-vm.md, or run scripts/test.sh --ui with PERCOLATOR_UI=local PERCOLATOR_ALLOW_LOCAL=1"
  exit 6
fi

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  if [[ -n "$clone" ]]; then
    "$tart" stop "$clone" --timeout 20 > /dev/null 2>&1 || true
    if [[ -n "$vm_pid" ]]; then
      kill "$vm_pid" > /dev/null 2>&1 || true
      wait "$vm_pid" > /dev/null 2>&1 || true
    fi
    if [[ "${PERCOLATOR_VM_KEEP:-}" != 1 ]]; then
      "$tart" delete "$clone" > /dev/null 2>&1 || true
    else
      # Renamed out of the percolator-run-* pattern so the next run's leftover sweep leaves it alone.
      if "$tart" rename "$clone" "percolator-keep-$slot" > /dev/null 2>&1; then
        log "kept clone percolator-keep-$slot (stopped; delete it by hand: tart delete percolator-keep-$slot)"
      else
        log "kept clone $clone (stopped; the next run's sweep may delete it)"
      fi
    fi
  fi
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# Queue for a vm slot and an xcode slot (lock order: vm first), then run this script again under both. The queue
# releases them when this run ends or dies. PERCOLATOR_VM_QUEUED stops a loop when xcslot fails open or is disabled
# (no ticket then: the clone name falls back to the pid).
if [[ ":${XCSLOT_HELD:-}:" != *:vm:* && -z "${PERCOLATOR_VM_QUEUED:-}" ]]; then
  export PERCOLATOR_VM_QUEUED=1
  # Whole lane: clone + boot + copy-in + tests can pass the 60 min cap, and boot/copy-in are silent at low CPU.
  # Limits go through env (an older xcslot on PATH rejects --max-run/--max-idle; it ignores the variables). Outer vm
  # ticket: its child is the inner xcslot, which may only be queue-waiting (up to XCSLOT_MAX_WAIT, 1 h; invalid = 1 h
  # as in xcslot), so no idle watchdog and a cap of that wait + the inner cap + 5 min (the inner kill's diagnostics and
  # grace; default 4h5m), so the inner ticket, which sees the test output, is the one that fires. Inner cap 0 = both
  # off. Inner xcode ticket: PERCOLATOR_VM_MAX_RUN (3 h), 30 min idle.
  wait_cap=$(seconds "${XCSLOT_MAX_WAIT:-3600}") || wait_cap=3600
  outer_cap=0
  ((inner_cap > 0)) && outer_cap=$((wait_cap + inner_cap + 300))
  XCSLOT_MAX_RUN=${outer_cap}s XCSLOT_MAX_IDLE=0 exec "$root/scripts/xcslot" run --pool vm --weight 1 --label "ui vm" -- \
    env XCSLOT_MAX_RUN="$max_run" XCSLOT_MAX_IDLE=30m "$root/scripts/xcslot" run --pool xcode --weight 1 --label "ui vm" -- "$0" "$@"
fi
# Only an xcode ticket names the clone (reclaim matches seqs against the xcode pool): when the inner xcode run failed
# open, XCSLOT_TICKET is still the outer vm ticket, whose seq could collide with a live xcode seq.
if [[ "${XCSLOT_TICKET:-}" == xcode:* ]]; then
  slot=${XCSLOT_TICKET##*:}
else
  # No xcode ticket (xcslot disabled or failed open): a name that cannot collide with a ticket seq.
  slot=pid$$
fi
clone="percolator-run-$slot"
log "slot $slot, image $image"

# Reclaim clones left by crashed runs: a seq-named clone whose xcode ticket is gone, a pid-named one whose pid is dead.
# Seqs only grow, so nothing ever reuses a dead run's name and its clone would stay forever.
reclaim_clones() {
  local live name id names
  if ! command -v jq > /dev/null; then
    echo "test-vm.sh: jq not found, skipping clone reclaim" >&2
    return 0
  fi
  # Clones first, tickets second: a run admitted after the snapshot makes its clone after the list, so it is never
  # in the list; the reverse order could delete a clone whose ticket the snapshot missed.
  names=$("$tart" list 2> /dev/null | awk '$1 == "local" && $2 ~ /^percolator-run-/ { print $2 }')
  live=$("$root/scripts/xcslot" status --json --pool xcode 2> /dev/null | jq -r '.pools[].running[], .pools[].waiting[] | .seq' 2> /dev/null) || return 0
  while IFS= read -r name; do
    [[ -n "$name" ]] || continue
    [[ "$name" == "$clone" ]] && continue
    id=${name#percolator-run-}
    if [[ "$id" =~ ^[0-9]+$ ]]; then
      grep -qx "$id" <<< "$live" && continue
    elif [[ "$id" =~ ^pid([0-9]+)$ ]]; then
      kill -0 "${BASH_REMATCH[1]}" 2> /dev/null && continue
    else
      continue
    fi
    log "removing leftover clone $name"
    "$tart" stop "$name" --timeout 5 > /dev/null 2>&1 || true
    "$tart" delete "$name" > /dev/null 2>&1 || true
  done <<< "$names"
}
reclaim_clones

# Our own name may still be left over from an earlier run with this ticket or pid.
"$tart" stop "$clone" --timeout 5 > /dev/null 2>&1 || true
"$tart" delete "$clone" > /dev/null 2>&1 || true
"$tart" clone "$image" "$clone"

run_log=$(mktemp -t percolator-vm)
"$tart" run "$clone" --no-graphics --no-audio --no-clipboard > "$run_log" 2>&1 &
vm_pid=$!

booted=0
boot_deadline=$((SECONDS + boot_timeout))
while ((SECONDS < boot_deadline)); do
  if "$tart" exec "$clone" true > /dev/null 2>&1; then booted=1; break; fi
  kill -0 "$vm_pid" 2> /dev/null || break
  sleep "$poll"
done
if ((booted == 0)); then
  log "VM did not come up; its log:"
  cat "$run_log" >&2
  exit 5
fi
rm -f "$run_log"

# Ship the worktree as git sees it (tracked and untracked, never ignored), minus files deleted but not yet staged.
log "copying $root into the guest"
(
  cd "$root"
  git ls-files -z --cached --others --exclude-standard --deduplicate | while IFS= read -r -d '' file; do
    [[ -e "$file" || -L "$file" ]] && printf '%s\0' "$file"
  done
) | COPYFILE_DISABLE=1 tar -C "$root" --null -T - -cf - \
  | "$tart" exec -i "$clone" sh -c 'rm -rf "$HOME/percolator" "$HOME/results.xcresult" && mkdir -p "$HOME/percolator" && tar -xf - -C "$HOME/percolator"'

# The guest has no signing certificate, so the build is ad-hoc signed. PERCOLATOR_UI_IN_VM stops test.sh routing again.
stamp=$(date +%Y%m%d-%H%M%S)-slot$slot
out="$results_root/$stamp"
mkdir -p "$out"
set +e
"$tart" exec "$clone" bash -c '
  eval "$(/opt/homebrew/bin/brew shellenv)"
  cd "$HOME/percolator"
  XCSLOT_DISABLE=1 PERCOLATOR_UI_IN_VM=1 scripts/test.sh --ui "$@" \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
    -resultBundlePath "$HOME/results.xcresult" 2>&1
' test-vm "$@" | tee "$out/ui.log"
status=${PIPESTATUS[0]}
set -e

log "collecting results into $out"
"$tart" exec "$clone" sh -c 'cd "$HOME" && tar -cf - results.xcresult 2> /dev/null' | tar -xf - -C "$out" 2> /dev/null || true

# A green run that executed nothing means a wrong -only-testing name or a file missing from the project.
if ((status == 0)) && ! grep -Eq 'Executed [1-9][0-9]* tests?,' "$out/ui.log"; then
  log "the run reported success but executed no tests"
  status=3
fi
exit "$status"
