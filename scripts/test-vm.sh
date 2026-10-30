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
# Per run: wait for a free slot (at most PERCOLATOR_VM_SLOTS VMs at once; Apple's license allows
# two macOS VMs per host), clone the golden image, boot it headless, copy this worktree in, run the
# suite, copy the result bundle and log back, then stop and delete the clone. The golden image is
# never run. Exit status: the tests' own; 3 if the lane ran zero tests; 4 if no slot freed in time;
# 5 if the VM would not boot; 6 if tart or the golden image is missing. Setup of the golden image: docs/ui-tests-vm.md.
#
# Environment (all optional):
#   PERCOLATOR_VM_IMAGE         golden image name (default percolator-golden)
#   PERCOLATOR_VM_SLOTS         concurrent VMs (default 2)
#   PERCOLATOR_VM_WAIT          seconds to wait for a slot (default 3600)
#   PERCOLATOR_VM_HOME          slot locks (default ~/.percolator-vm)
#   PERCOLATOR_VM_RESULTS       where results land (default <worktree>/.build/vm-results)
#   PERCOLATOR_VM_KEEP=1        stop the clone but don't delete it (debugging)
#   PERCOLATOR_VM_BOOT_TIMEOUT  seconds to wait for the guest agent (default 240)
#   PERCOLATOR_VM_POLL          seconds between slot/boot polls (default 5)
#   TART                        the tart binary (default tart; tests stub it)
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)
tart=${TART:-tart}
image=${PERCOLATOR_VM_IMAGE:-percolator-golden}
max_slots=${PERCOLATOR_VM_SLOTS:-2}
wait_limit=${PERCOLATOR_VM_WAIT:-3600}
vm_home=${PERCOLATOR_VM_HOME:-$HOME/.percolator-vm}
results_root=${PERCOLATOR_VM_RESULTS:-$root/.build/vm-results}
boot_timeout=${PERCOLATOR_VM_BOOT_TIMEOUT:-240}
poll=${PERCOLATOR_VM_POLL:-5}
slots="$vm_home/slots"

slot=""
clone=""
vm_pid=""

log() { echo "[test-vm] $*" >&2; }

if ! command -v "$tart" > /dev/null || ! "$tart" list 2> /dev/null | awk -v image="$image" '$1 == "local" && $2 == image { found = 1 } END { exit !found }'; then
  log "no '$image' VM image (or no tart) on this Mac; see docs/ui-tests-vm.md, or run scripts/test.sh --ui with PERCOLATOR_UI=local PERCOLATOR_ALLOW_LOCAL=1"
  exit 6
fi

# A lock is stale when its owner is gone; one with no owner file yet is a slot being taken, stale only once a minute old.
reclaim_if_stale() {
  local dir=$1 pid
  if [[ -f "$dir/owner" ]]; then
    pid=$(sed -n 's/^pid=//p' "$dir/owner")
    [[ -n "$pid" ]] && kill -0 "$pid" 2> /dev/null && return 1
  else
    [[ -n $(find "$dir" -maxdepth 0 -mmin +1 2> /dev/null) ]] || return 1
  fi
  # mv is atomic: of several reclaimers only one wins.
  if mv "$dir" "$dir.stale.$$" 2> /dev/null; then
    rm -rf "$dir.stale.$$"
    log "reclaimed stale slot ${dir##*/}"
  fi
  return 0
}

acquire_slot() {
  local deadline=$((SECONDS + wait_limit)) n dir announced=0
  mkdir -p "$slots"
  while :; do
    for ((n = 1; n <= max_slots; n++)); do
      dir="$slots/$n"
      if mkdir "$dir" 2> /dev/null; then
        printf 'pid=%s\nworktree=%s\nstarted=%s\n' "$$" "$root" "$(date -u +%FT%TZ)" > "$dir/owner"
        slot=$n
        return 0
      fi
      reclaim_if_stale "$dir" && n=$((n - 1))
    done
    if ((SECONDS >= deadline)); then
      log "no free VM slot after ${wait_limit}s"
      return 1
    fi
    if ((announced == 0)); then
      log "all $max_slots VM slots busy, waiting:"
      for ((n = 1; n <= max_slots; n++)); do
        log "  slot $n: $(sed -n 's/^worktree=//p' "$slots/$n/owner" 2> /dev/null)"
      done
      announced=1
    fi
    sleep "$poll"
  done
}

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
      log "kept clone $clone (stopped)"
    fi
  fi
  [[ -n "$slot" ]] && rm -rf "$slots/$slot"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

acquire_slot || exit 4
log "slot $slot, image $image"

clone="percolator-run-$slot"
# The slot is ours, so a clone left by a crashed run is garbage.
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
  PERCOLATOR_UI_IN_VM=1 scripts/test.sh --ui "$@" \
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
