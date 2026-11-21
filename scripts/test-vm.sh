#!/usr/bin/env bash
# Run the Mac UI tests inside a throwaway clone of the golden Tart VM, so they never touch the
# host's screen, apps or ~/.percolator-dev and can run while the host is locked.
#
# Usage:
#   scripts/test-vm.sh -only-testing:PercolatorMacUITests/SidebarUITests 2>&1 | xcsift -f toon -E
#   scripts/test-vm.sh                       # the whole UI lane
# Test-only arguments (scripts/test-args.sh: -only-testing, -resultBundlePath is ours, ...) go to the guest's
# `xcodebuild test-without-building`; the rest (build settings, -configuration) to the host build. The output is raw
# xcodebuild output, so pipe it through xcsift. `scripts/test.sh --ui` calls this script itself when the VM exists.
#
# Per run (#684: only build and boot hold an xcode ticket):
#   1. Host build: `xcodebuild build-for-testing` of the app + UI-test bundle, ad-hoc signed (the guest has no signing
#      certificate), in its own DerivedData (PERCOLATOR_VM_DERIVED), under an xcode ticket (`build ui vm`).
#   2. A vm seat (pool `vm`, at most 2 VMs: Apple's license allows two macOS VMs per host) for the rest. Clone the
#      golden image (`percolator-run-vm<vm seq>`), boot it headless under a short xcode ticket (`boot ui vm`), check the
#      guest's Xcode matches this Mac's, copy the worktree and the built products in at this worktree's own absolute
#      path (tests find fixtures via #filePath; the .xctestrun names products by path), run `test-without-building`
#      under pool `tests` (`ui vm`: no build budget; its watchdog sees the guest output, hang reports), copy the result
#      bundle and log back, then stop and delete the clone. The golden image is never run.
# Exit status: the tests' own; 3 if the lane ran zero tests; 5 if the VM would not boot; 6 if tart or the golden image
# is missing; 7 if the guest's Xcode differs from this Mac's (rebuild the image: docs/ui-tests-vm.md); 75 if no slot
# freed in time; 124 if xcslot killed a hung step (its hang report is on this host, in the queue's hangs/ dir); 2 if
# PERCOLATOR_VM_MAX_RUN is not a duration or PERCOLATOR_VM_RESULTS_KEEP not a count; a failed host build's status.
# Setup of the golden image: docs/ui-tests-vm.md.
#
# Environment (all optional):
#   XCSLOT_VM_BUDGET            concurrent VMs (default 2); XCSLOT_MAX_WAIT seconds to wait for a slot (default 3600);
#                               XCSLOT_HOME the queue (packages/PercolatorSlots/AGENTS.md)
#   PERCOLATOR_VM_MAX_RUN       run cap of the test step (default 3h; durations as xcslot: 90, 90s, 30m, 2h; 0 = no
#                               cap). `scripts/test.sh --ui` sets it from PERCOLATOR_TEST_MAX_RUN_UI /
#                               PERCOLATOR_TEST_MAX_RUN. The vm ticket's cap follows.
#   PERCOLATOR_VM_IMAGE         golden image name (default percolator-golden)
#   PERCOLATOR_VM_RESULTS       where results land (default <worktree>/.build/vm-results)
#   PERCOLATOR_VM_RESULTS_KEEP  result folders kept there, newest first (default 5; scripts/retention.sh, #798): older
#                               ones are removed as a run ends, however it ended; never a run still in progress
#                               (its folder's .running holds a live pid).
#   PERCOLATOR_VM_DERIVED       the host build's DerivedData (default <worktree>/.build/vm-derived)
#   PERCOLATOR_VM_KEEP=1        stop the clone but don't delete it (debugging)
#   PERCOLATOR_VM_BOOT_TIMEOUT  seconds to wait for the guest agent (default 240)
#   PERCOLATOR_VM_POLL          seconds between boot polls (default 5)
#   TART                        the tart binary (default tart; tests stub it)
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)
tart=${TART:-tart}
image=${PERCOLATOR_VM_IMAGE:-percolator-golden}
results_root=${PERCOLATOR_VM_RESULTS:-$root/.build/vm-results}
derived=${PERCOLATOR_VM_DERIVED:-$root/.build/vm-derived}
boot_timeout=${PERCOLATOR_VM_BOOT_TIMEOUT:-240}
poll=${PERCOLATOR_VM_POLL:-5}
clone=""
vm_pid=""

log() { echo "[test-vm] $*" >&2; }

# Boot step (run by this script under its `boot ui vm` ticket): start the clone headless, record the tart pid, wait
# for the guest agent. Exit 0 booted, 5 not (the VM log on stderr). The tart process outlives this step (it is not
# waited for; xcslot reaps only the step), the caller stops it.
if [[ "${1:-}" == --boot ]]; then
  boot_clone=$2 boot_log=$3 boot_pid_file=$4
  "$tart" run "$boot_clone" --no-graphics --no-audio --no-clipboard > "$boot_log" 2>&1 < /dev/null &
  boot_pid=$!
  echo "$boot_pid" > "$boot_pid_file"
  boot_deadline=$((SECONDS + boot_timeout))
  while ((SECONDS < boot_deadline)); do
    "$tart" exec "$boot_clone" true > /dev/null 2>&1 && exit 0
    kill -0 "$boot_pid" 2> /dev/null || break
    sleep "$poll"
  done
  log "VM did not come up; its log:"
  cat "$boot_log" >&2
  exit 5
fi

# split_test_args, has_test_scope.
source "$root/scripts/test-args.sh"
# retention_keep, stale_vm_results, prune_stale.
source "$root/scripts/retention.sh"
if ! results_keep=$(retention_keep PERCOLATOR_VM_RESULTS_KEEP "$RETENTION_VM_RESULTS_DEFAULT" 2>&1); then
  log "$results_keep"
  exit 2
fi

# seconds <duration>: xcslot duration (90, 90s, 30m, 2h) in seconds; fails on anything else.
seconds() {
  [[ "$1" =~ ^([0-9]+)([smh]?)$ ]] || return 1
  local n=$((10#${BASH_REMATCH[1]}))
  case ${BASH_REMATCH[2]} in m) n=$((n * 60)) ;; h) n=$((n * 3600)) ;; esac
  echo "$n"
}
max_run=${PERCOLATOR_VM_MAX_RUN:-3h}
if ! test_cap=$(seconds "$max_run"); then
  log "PERCOLATOR_VM_MAX_RUN='$max_run' is not a duration (90, 90s, 30m, 2h; 0 = no cap)"
  exit 2
fi

if ! command -v "$tart" > /dev/null || ! "$tart" list 2> /dev/null | awk -v image="$image" '$1 == "local" && $2 == image { found = 1 } END { exit !found }'; then
  log "no '$image' VM image (or no tart) on this Mac; see docs/ui-tests-vm.md, or run scripts/test.sh --ui with PERCOLATOR_UI=local PERCOLATOR_ALLOW_LOCAL=1"
  exit 6
fi

split_test_args "$@"

# Stage 1, no ticket held: build on the host under an xcode ticket, then queue for a vm seat and run this script again
# under it. PERCOLATOR_VM_QUEUED marks stage 2 (also when xcslot fails open or is disabled: no loop, no second build).
if [[ ":${XCSLOT_HELD:-}:" != *:vm:* && -z "${PERCOLATOR_VM_QUEUED:-}" ]]; then
  log "building the app and UI tests on this Mac (DerivedData $derived)"
  rc=0
  "$root/scripts/xcslot" run --pool xcode --weight auto:1 --label "build ui vm" -- xcodebuild build-for-testing \
    -project "$root/apps/mac/Percolator.xcodeproj" -scheme Percolator -destination 'platform=macOS' \
    -derivedDataPath "$derived" -skipPackagePluginValidation \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
    ${build_args[@]+"${build_args[@]}"} || rc=$?
  if ((rc != 0)); then
    log "the host build failed (exit $rc)"
    exit "$rc"
  fi
  export PERCOLATOR_VM_QUEUED=1
  # vm ticket: no idle watchdog (its child may wait up to XCSLOT_MAX_WAIT for the boot ticket, silent; 1 h, invalid =
  # 1 h as in xcslot); cap = that wait + the test step's cap + 15 min (boot, copy-in, collection, the test step's kill
  # grace; default 4h15m), so the test step, which sees the guest output, is the one that fires. Test cap 0 = both off.
  # Limits via env: an older xcslot on PATH rejects --max-run/--max-idle and ignores the variables.
  wait_cap=$(seconds "${XCSLOT_MAX_WAIT:-3600}") || wait_cap=3600
  vm_cap=0
  ((test_cap > 0)) && vm_cap=$((wait_cap + test_cap + 900))
  XCSLOT_MAX_RUN=${vm_cap}s XCSLOT_MAX_IDLE=0 exec "$root/scripts/xcslot" run --pool vm --weight 1 --label "ui vm" -- "$0" "$@"
fi

# Stage 2, holding the vm seat. The vm ticket's seq names the clone (reclaim matches seqs against the vm pool).
if [[ "${XCSLOT_TICKET:-}" == vm:* ]]; then
  slot=vm${XCSLOT_TICKET##*:}
else
  # No vm ticket (xcslot disabled or failed open): a name that cannot collide with a ticket seq.
  slot=pid$$
fi
clone="percolator-run-$slot"
log "slot $slot, image $image"

xctestrun=$(ls -t "$derived/Build/Products/"*.xctestrun 2> /dev/null | head -n 1 || true)
if [[ -z "$xctestrun" ]]; then
  log "no .xctestrun in $derived/Build/Products after the host build"
  exit 1
fi

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  if [[ -n "$clone" ]]; then
    "$tart" stop "$clone" --timeout 20 > /dev/null 2>&1 || true
    if [[ -n "$vm_pid" ]]; then
      # Started by the boot step, not our child: no wait.
      kill "$vm_pid" > /dev/null 2>&1 || true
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
  [[ -n "${boot_dir:-}" ]] && rm -rf "$boot_dir"
  [[ -n "${out:-}" ]] && rm -f "$out/.running"
  stale_vm_results "$results_root" "$results_keep" | prune_stale || true
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# live_seqs <pool>: the seqs of that pool's tickets (running and waiting); fails when unreadable.
live_seqs() {
  "$root/scripts/xcslot" status --json --pool "$1" 2> /dev/null | jq -r '.pools[].running[], .pools[].waiting[] | .seq' 2> /dev/null
}

# Reclaim clones left by crashed runs: `vm<seq>` whose vm ticket is gone, `<seq>` (named by xcode seqs before #684)
# whose xcode ticket is gone, `pid<n>` whose pid is dead. Seqs only grow, so nothing ever reuses a dead run's name and
# its clone would stay forever.
reclaim_clones() {
  local live_vm live_xcode name id names
  if ! command -v jq > /dev/null; then
    echo "test-vm.sh: jq not found, skipping clone reclaim" >&2
    return 0
  fi
  # Clones first, tickets second: a run admitted after the snapshot makes its clone after the list, so it is never
  # in the list; the reverse order could delete a clone whose ticket the snapshot missed.
  names=$("$tart" list 2> /dev/null | awk '$1 == "local" && $2 ~ /^percolator-run-/ { print $2 }')
  live_vm=$(live_seqs vm) || return 0
  live_xcode=$(live_seqs xcode) || return 0
  while IFS= read -r name; do
    [[ -n "$name" ]] || continue
    [[ "$name" == "$clone" ]] && continue
    id=${name#percolator-run-}
    if [[ "$id" =~ ^vm([0-9]+)$ ]]; then
      grep -qx "${BASH_REMATCH[1]}" <<< "$live_vm" && continue
    elif [[ "$id" =~ ^[0-9]+$ ]]; then
      grep -qx "$id" <<< "$live_xcode" && continue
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

# Boot under a short xcode ticket of its own (a booting macOS guest keeps its vCPUs busy). Lock order vm -> xcode.
boot_dir=$(mktemp -d -t percolator-vm-boot)
rc=0
"$root/scripts/xcslot" run --pool xcode --weight 1 --label "boot ui vm" -- "$0" --boot "$clone" "$boot_dir/run.log" "$boot_dir/pid" || rc=$?
vm_pid=$(cat "$boot_dir/pid" 2> /dev/null || true)
((rc == 0)) || exit "$rc"

# Products built by this Mac's Xcode run against the guest's (testmanagerd, XCTest): they must be the same build.
host_xcode=$(xcodebuild -version 2> /dev/null || true)
guest_xcode=$("$tart" exec "$clone" xcodebuild -version 2> /dev/null || true)
if [[ -z "$host_xcode" || "$host_xcode" != "$guest_xcode" ]]; then
  log "the guest's Xcode ($(echo ${guest_xcode:-unknown})) is not this Mac's ($(echo ${host_xcode:-unknown})): rebuild '$image' with a matching Xcode (docs/ui-tests-vm.md)"
  exit 7
fi

# guest_dir <path>: an empty directory at <path> in the guest, owned by the guest user (the path is this Mac's, e.g.
# under /Users/<host user>, so its parents may need root; the golden image's admin has passwordless sudo).
guest_dir() {
  "$tart" exec "$clone" sudo -n sh -c 'rm -rf "$1" && mkdir -p "$1" && chown "$SUDO_USER" "$1"' guest-dir "$1"
}

# Ship the worktree as git sees it (tracked and untracked, never ignored), minus files deleted but not yet staged, to
# the same absolute path: the tests locate fixtures by #filePath.
log "copying $root and the built products into the guest"
guest_dir "$root"
(
  cd "$root"
  git ls-files -z --cached --others --exclude-standard --deduplicate | while IFS= read -r -d '' file; do
    [[ -e "$file" || -L "$file" ]] && printf '%s\0' "$file"
  done
) | COPYFILE_DISABLE=1 tar -C "$root" --null -T - -cf - \
  | "$tart" exec -i "$clone" tar -xf - -C "$root"
# The products at their host path too: the .xctestrun and the scheme's PERCOLATORD_BINARY name them by path.
guest_dir "$derived/Build"
COPYFILE_DISABLE=1 tar -C "$derived/Build" -cf - Products | "$tart" exec -i "$clone" tar -xf - -C "$derived/Build"

scope=(-only-testing:PercolatorMacUITests)
has_test_scope ${test_args[@]+"${test_args[@]}"} && scope=()
stamp=$(date +%Y%m%d-%H%M%S)-$slot
out="$results_root/$stamp"
mkdir -p "$out"
# In use until cleanup: another run's retention and the daemon's disk.disposable sweep (#807) leave the folder
# alone while this pid lives.
echo $$ > "$out/.running"
# Test step: pool `tests` holds no build budget; its watchdog (cap PERCOLATOR_VM_MAX_RUN, 30 min idle) sees the
# guest's output and writes the hang report. Lock order vm -> tests.
set +e
XCSLOT_MAX_RUN="$max_run" XCSLOT_MAX_IDLE=30m "$root/scripts/xcslot" run --pool tests --weight 1 --label "ui vm" -- \
  "$tart" exec "$clone" bash -c '
  eval "$(/opt/homebrew/bin/brew shellenv)"
  cd "$1"
  xctestrun=$2
  shift 2
  rm -rf "$HOME/results.xcresult"
  xcodebuild test-without-building -xctestrun "$xctestrun" -destination platform=macOS "$@" \
    -resultBundlePath "$HOME/results.xcresult" 2>&1
' test-vm "$root" "$xctestrun" ${scope[@]+"${scope[@]}"} ${test_args[@]+"${test_args[@]}"} | tee "$out/ui.log"
status=${PIPESTATUS[0]}
set -e

log "collecting results into $out"
"$tart" exec "$clone" sh -c 'cd "$HOME" && tar -cf - results.xcresult 2> /dev/null' | tar -xf - -C "$out" 2> /dev/null || true

# A green run that executed nothing means a wrong -only-testing name or a file missing from the project.
if ((status == 0)) && ! grep -Eq 'Executed [1-9][0-9]* tests?,' "$out/ui.log"; then
  log "the run reported success but executed no tests"
  status=3
fi
# #882: xcodebuild relaunches a crashed app host and exits 0 when the relaunch passes (as test.sh's run_tests).
if ((status == 0)) && grep -q 'Restarting after unexpected exit' "$out/ui.log"; then
  echo "error: test-vm.sh: the test host crashed and was relaunched (\"Restarting after unexpected exit\" above); xcodebuild did not count it as a failure" >&2
  status=1
fi
exit "$status"
