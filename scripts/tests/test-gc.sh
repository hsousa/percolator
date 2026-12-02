#!/usr/bin/env bash
# Tests for scripts/gc.sh and scripts/retention.sh (#798) on a throwaway repo with two worktrees, a fake DerivedData,
# stub `xcrun` and `tart`, and the real xcslot queue in a throwaway XCSLOT_HOME; and this repo's .percolator.json
# disk.disposable rules (#807). Run: scripts/tests/test-gc.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
gc="$here/../gc.sh"
xcslot=$("$here/../checkout-xcslot.sh") || { echo "FAIL building xcslot"; exit 1; }
export GC_XCSLOT=$xcslot
# A physical path: git prints worktrees that way.
work=$(cd -- "$(mktemp -d)" && pwd -P)
holders=()
trap 'kill ${holders[@]+"${holders[@]}"} 2> /dev/null; rm -rf "$work"' EXIT
failures=0

check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out"; fi
}

# MARK: retention.sh

source "$here/../retention.sh"

[[ $(env -u KEEP_T bash -c 'source "$0"; retention_keep KEEP_T 5' "$here/../retention.sh") == 5 ]]
check "retention_keep: unset is the default" $?
[[ $(KEEP_T=07 retention_keep KEEP_T 5) == 7 ]]; check "retention_keep: a count, leading zero and all" $?
for bad in 0 -1 x 1.5 ""; do
  KEEP_T=$bad retention_keep KEEP_T 5 > "$work/out" 2>&1
  status=$?
  # Empty counts as unset.
  if [[ -z "$bad" ]]; then [[ $status -eq 0 ]]; else [[ $status -eq 2 ]] && grep -q "KEEP_T='$bad' is not a count" "$work/out"; fi
  check "retention_keep: '$bad'" $?
done

runs="$work/stamped dir"
mkdir -p "$runs"
for n in 1 2 3 4; do
  mkdir "$runs/2026111$n-101010-idle.xcresult" "$runs/2026111$n-101010-idle.trace"
  touch "$runs/2026111$n-101010-idle.trace.log" "$runs/2026111$n-101010-idle.txt"
done
touch "$runs/20261119-101010-load.txt"  # a summary alone is not a run
mkdir "$runs/DerivedData" "$runs/notes.xcresult"
stale_perf_runs "$runs" 2 | sort > "$work/out"
printf '%s\n' "$runs/20261111-101010-idle.trace" "$runs/20261111-101010-idle.trace.log" "$runs/20261111-101010-idle.xcresult" \
  "$runs/20261112-101010-idle.trace" "$runs/20261112-101010-idle.trace.log" "$runs/20261112-101010-idle.xcresult" \
  | sort | diff - "$work/out" > "$work/diff"
status=$?; cp "$work/diff" "$work/out"
check "stale_perf_runs: bundles, traces and trace logs of all but the newest runs; summaries and unstamped entries never" $status
stale_vm_results "$runs" 99 > "$work/out"
[[ ! -s "$work/out" ]]; check "stale_stamped: fewer entries than the count lists nothing" $?
stale_vm_results "$work/absent" 1 > "$work/out" 2>&1
[[ $? -eq 0 && ! -s "$work/out" ]]; check "stale_stamped: a missing folder lists nothing" $?
rm -rf "$runs/20261111-101010-idle.trace"  # the oldest stale run has no trace
bash -c 'set -euo pipefail; source "$0"; stale_perf_runs "$1" 2 | prune_stale; echo survived' "$here/../retention.sh" "$runs" > "$work/out" 2>&1
grep -qx survived "$work/out"; check "stale_perf_runs: a stale run without a trace does not end an errexit + pipefail caller" $?
[[ ! -e "$runs/20261112-101010-idle.xcresult" && -e "$runs/20261113-101010-idle.xcresult" && -e "$runs/20261111-101010-idle.txt" \
  && -d "$runs/DerivedData" && -d "$runs/notes.xcresult" ]]
check "prune_stale: removes exactly the listed paths (a folder with a space)" $?

live="$work/live results"
mkdir -p "$live/20261111-101010-vm1" "$live/20261112-101010-vm2" "$live/20261113-101010-vm3" "$live/20261114-101010-vm4"
echo $$ > "$live/20261111-101010-vm1/.running"
echo 999999 > "$live/20261112-101010-vm2/.running"
echo junk > "$live/20261113-101010-vm3/.running"
stale_vm_results "$live" 1 | sort > "$work/out"
printf '%s\n' "$live/20261112-101010-vm2" "$live/20261113-101010-vm3" | diff - "$work/out" > /dev/null
check "stale_vm_results: a folder whose .running pid lives is in use; a dead pid's or an unreadable one is stale" $?

# MARK: gc.sh fixture

old() { find "$@" -exec touch -t 202601010000 {} +; }

# tree <root>: what a used worktree holds.
tree() {
  local n
  mkdir -p "$1/.build/vm-results/notes" "$1/.build/vm-derived/Build" "$1/.build/perf/DerivedData"
  for n in 1 2 3 4 5 6 7; do
    mkdir -p "$1/.build/vm-results/2026111$n-101010-vm$n/results.xcresult" "$1/.build/perf/2026111$n-101010-idle.xcresult"
    echo summary > "$1/.build/perf/2026111$n-101010-idle.txt"
  done
  mkdir -p "$1/.build/bench/run1/work/core-1" "$1/.build/bench/run1/store"
  echo summary > "$1/.build/bench/run1/summary.txt"
  mkdir -p "$1/packages/Pkg A/.build/coverage/debug" "$1/packages/Pkg A/.build/diff-coverage" \
    "$1/packages/Pkg A/.build/index-build" "$1/packages/Pkg A/.build/arm64-apple-macosx" "$1/tools/Tool/.build/coverage"
}

plist() { # plist <DerivedData folder> <WorkspacePath>
  mkdir -p "$1/Build"
  cat > "$1/info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>WorkspacePath</key><string>$2</string></dict></plist>
PLIST
}

sim() { # sim <udid> <name> <state> <isAvailable>
  local data="$work/sims/$1/data"
  mkdir -p "$data/Library/Caches/com.apple.coresymbolicationd" "$data/Library/Preferences" \
    "$data/Containers/Data/Application/APP/Library/Application Support/PRBPosterExtensionDataStore/x"
  jq -n --arg data "$data" --arg name "$2" --arg state "$3" --argjson available "$4" \
    '{dataPath: $data, name: $name, state: $state, isAvailable: $available, udid: "x"}'
}

main="$work/main repo"
other="$work/other tree"
fixture() {
  rm -rf "$main" "$other" "$work/dd" "$work/sims" "$work/log"
  : > "$work/log"
  mkdir -p "$main"
  git -C "$main" init -q
  git -C "$main" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
  git -C "$main" worktree add -q --detach "$other" > /dev/null 2>&1 || echo "FAIL fixture: git worktree add"
  tree "$main"
  tree "$other"
  # The other worktree's build output was last touched long ago.
  old "$other/packages" "$other/tools"

  plist "$work/dd/Live-aaa" "$main"
  plist "$work/dd/Gone-bbb" "$work/removed-worktree/apps/mac/Percolator.xcodeproj"
  plist "$work/dd/Old-ccc" "$main"
  old "$work/dd/Old-ccc"
  mkdir -p "$work/dd/ModuleCache.noindex/x" "$work/dd/Broken-ddd/Build"
  echo "not a plist" > "$work/dd/Broken-ddd/info.plist"
  old "$work/dd/ModuleCache.noindex" "$work/dd/Broken-ddd"
  mkdir -p "$work/dd/NoPath-eee"
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>LastAccessedDate</key><string>x</string></dict></plist>\n' \
    > "$work/dd/NoPath-eee/info.plist"
  old "$work/dd/NoPath-eee"

  mkdir -p "$work/sims"
  jq -n --argjson a "$(sim S1 ptr-1-iPhone Shutdown true)" --argjson b "$(sim S2 ptr-2-iPhone Booted true)" \
    --argjson c "$(sim S3 'iPhone 17' Shutdown true)" --argjson d "$(sim S4 ptr-9-iPhone Shutdown false)" \
    '{devices: {"com.apple.CoreSimulator.SimRuntime.iOS-27-0": [$a, $b, $c], "gone-runtime": [$d]}}' > "$work/sims.json"
}

mkdir -p "$work/bin"
cat > "$work/bin/xcrun" << 'STUB'
#!/usr/bin/env bash
[[ "$*" == "simctl list devices --json" ]] && { [[ -n "${STUB_NO_SIMS:-}" ]] && exit 1; cat "$STUB_SIMS"; exit 0; }
echo "xcrun $*" >> "$STUB_LOG"
[[ -z "${STUB_SIMCTL_FAIL:-}" ]]
STUB
cat > "$work/bin/tart" << 'STUB'
#!/usr/bin/env bash
if [[ "$1" == list ]]; then
  echo "Source Name              Disk   Size  Accessed   State"
  [[ -n "${STUB_NO_GOLDEN:-}" ]] || echo "local  xcslot-golden-27C5001 140 GB 90 GB 1 hour ago stopped"
  echo "local  percolator-keep-vm3 140 GB 90 GB 1 hour ago stopped"
  echo "OCI    ghcr.io/cirruslabs/macos-golden-gate-xcode:27.2 140 GB 60 GB 2 days ago stopped"
  echo "OCI    ghcr.io/cirruslabs/macos-golden-gate-xcode@sha256:abc 140 GB 60 GB 2 days ago stopped"
  exit 0
fi
echo "tart $*" >> "$STUB_LOG"
[[ -z "${STUB_TART_FAIL:-}" ]]
STUB
chmod +x "$work/bin/xcrun" "$work/bin/tart"

run() { # run [env assignments...] -- [gc.sh args...]; sets $status
  local assignments=()
  while [[ $# -gt 0 && "$1" != -- ]]; do assignments+=("$1"); shift; done
  shift
  env -u PERCOLATOR_VM_RESULTS_KEEP -u PERCOLATOR_PERF_KEEP -u PERCOLATOR_VM_IMAGE PATH="$work/bin:$PATH" \
    TART="$work/bin/tart" STUB_LOG="$work/log" STUB_SIMS="$work/sims.json" XCSLOT_HOME="$work/slots" XCSLOT_VM_IMAGES_DIR="$work/vm-images" \
    GC_ROOT="$main" GC_DERIVED_DATA="$work/dd" ${assignments[@]+"${assignments[@]}"} "$gc" "$@" > "$work/out" 2>&1
  status=$?
}

snapshot() { find "$main" "$other" "$work/dd" "$work/sims" -not -path '*/.git/*' | sort; }
listed() { grep -q "	$1\$" "$work/out"; }

trees() { find "$main" "$other" -not -path '*/.git/*' | sort; }

# MARK: gc.sh --worktree

fixture
snapshot > "$work/before"
run -- --worktree --dry-run
[[ $status -eq 0 ]] && snapshot | diff -q - "$work/before" > /dev/null && [[ ! -s "$work/log" ]]
check "worktree dry-run: exits 0 and removes nothing" $?
grep -Eq '^would free [0-9.]+ (KB|MB|GB)$' "$work/out"; check "worktree dry-run: the total it would free" $?
sed '$d' "$work/out" > "$work/dry"
listed "$main/packages/Pkg A/.build/diff-coverage"; check "worktree dry-run: names the coverage profile" $?

run -- --worktree
[[ $status -eq 0 ]] && sed '$d' "$work/out" | diff - "$work/dry" > /dev/null && grep -Eq '^freed [0-9.]+ (KB|MB|GB)$' "$work/out"
check "worktree: lists what the dry-run listed, then what it freed" $?
[[ ! -e "$main/packages/Pkg A/.build/diff-coverage" ]]; check "worktree: the coverage profile goes (the branch is done)" $?
snapshot | grep -v '/packages/Pkg A/.build/diff-coverage$' | diff - <(grep -v '/packages/Pkg A/.build/diff-coverage$' "$work/before") > "$work/diff"
status=$?; cp "$work/diff" "$work/out"
check "worktree: nothing else goes (run output, coverage builds, indexes: the daemon's disk.disposable)" $status
[[ ! -s "$work/log" ]]; check "worktree: no simulator or image is touched" $?
run GC_ROOT="$other" -- --worktree
[[ $status -eq 0 && ! -e "$other/packages/Pkg A/.build/diff-coverage" && -d "$other/packages/Pkg A/.build/coverage" \
  && -d "$other/packages/Pkg A/.build/index-build" && -d "$other/tools/Tool/.build/coverage" \
  && -d "$main/.build/vm-results/notes" ]]
check "worktree: an old coverage build and index stay (a name with a space); the profile goes" $?

env XCSLOT_HOME="$work/slots" "$xcslot" run --pool tests --label gc-holder -- sleep 60 > /dev/null 2>&1 &
holders+=($!)
for _ in $(seq 1 150); do
  [[ $(find "$work/slots" -path '*/pools/*/tickets/*.json' 2> /dev/null | wc -l) -gt 0 ]] && break
  sleep 0.2
done
[[ $(find "$work/slots" -path '*/pools/*/tickets/*.json' 2> /dev/null | wc -l) -gt 0 ]]
check "a holder has a ticket (positive control)" $?
fixture
run -- --worktree
[[ $status -eq 0 && ! -e "$main/packages/Pkg A/.build/diff-coverage" ]]
check "worktree: runs while another worktree holds a ticket" $?

# A ticket of this worktree (a coverage run here): its files are in use.
(cd "$main/packages" && exec env XCSLOT_HOME="$work/slots" "$xcslot" run --pool tests --label gc-own -- sleep 60 > /dev/null 2>&1) &
holders+=($!)
for _ in $(seq 1 150); do
  [[ $(find "$work/slots" -path '*/pools/*/tickets/*.json' 2> /dev/null | wc -l) -gt 1 ]] && break
  sleep 0.2
done
fixture
snapshot > "$work/before"
run -- --worktree
[[ $status -eq 75 ]] && grep -q "1 xcslot ticket(s) running or waiting in $main " "$work/out" && snapshot | diff -q - "$work/before" > /dev/null
check "worktree: a ticket of this worktree exits 75 and removes nothing" $?
run GC_ROOT="$other" -- --worktree
[[ $status -eq 0 ]]; check "worktree: a sibling worktree's ticket does not hold this one" $?
kill "${holders[1]}" 2> /dev/null; wait "${holders[1]}" 2> /dev/null; holders=("${holders[0]}")
run GC_XCSLOT=false -- --worktree
[[ $status -eq 1 ]] && grep -q 'cannot read the xcslot queue' "$work/out"
check "worktree: an unreadable queue exits 1" $?

# MARK: gc.sh machine-wide

fixture
snapshot > "$work/before"
run --
[[ $status -eq 75 ]] && grep -q '1 xcslot ticket(s) running or waiting' "$work/out" \
  && snapshot | diff -q - "$work/before" > /dev/null && [[ ! -s "$work/log" ]]
check "machine-wide: a held ticket exits 75 and removes nothing" $?
run -- --dry-run
[[ $status -eq 75 ]]; check "machine-wide: a dry-run with a held ticket exits 75 too" $?
kill "${holders[@]}" 2> /dev/null; wait "${holders[@]}" 2> /dev/null; holders=()

run GC_XCSLOT=false --
[[ $status -eq 1 ]] && grep -q 'cannot read the xcslot queue' "$work/out" && snapshot | diff -q - "$work/before" > /dev/null
check "machine-wide: an unreadable queue exits 1 and removes nothing" $?

run -- --dry-run
[[ $status -eq 0 ]] && snapshot | diff -q - "$work/before" > /dev/null && [[ ! -s "$work/log" ]]
check "machine-wide dry-run: exits 0, removes nothing, deletes no image or simulator" $?
sed '$d' "$work/out" > "$work/dry"

trees > "$work/trees"
run --
[[ $status -eq 0 ]] && sed '$d' "$work/out" | diff - "$work/dry" > "$work/diff"
ok=$?; [[ $ok -eq 0 ]] || cp "$work/diff" "$work/out"
check "machine-wide: lists what the dry-run listed" $ok
run_out=$(cat "$work/out")
trees | diff - "$work/trees" > "$work/diff"
status=$?; cp "$work/diff" "$work/out"
check "machine-wide: worktrees are left to the daemon (run output, old builds, profiles all stay)" $status
[[ -d "$work/dd/Live-aaa" && -d "$work/dd/Gone-bbb" && ! -e "$work/dd/Old-ccc" ]]
check "DerivedData: a recent one stays (also one whose workspace is gone: the daemon's, #802); an untouched one goes" $?
[[ -d "$work/dd/ModuleCache.noindex" && -d "$work/dd/Broken-ddd" && -d "$work/dd/NoPath-eee" ]]
check "DerivedData: no info.plist, an unreadable one, one without WorkspacePath are left alone" $?
s1="$work/sims/S1/data"
[[ ! -e "$s1/Library/Caches/com.apple.coresymbolicationd" && -d "$s1/Library/Preferences" \
  && ! -e "$s1/Containers/Data/Application/APP/Library/Application Support/PRBPosterExtensionDataStore" ]]
check "simulators: a shut-down ptr-* simulator loses its two caches only" $?
[[ -d "$work/sims/S2/data/Library/Caches/com.apple.coresymbolicationd" && -d "$work/sims/S3/data/Library/Caches/com.apple.coresymbolicationd" ]]
check "simulators: a booted ptr-* simulator and another project's are left alone" $?
[[ $(grep -c '^xcrun simctl delete unavailable$' "$work/log") -eq 1 && -d "$work/sims/S4/data" ]] \
  && grep -q '	unavailable simulator ptr-9-iPhone$' <<< "$run_out"
check "simulators: unavailable ones are named and deleted through simctl" $?
[[ $(grep -c '^tart delete ' "$work/log") -eq 2 ]] && grep -qx 'tart delete ghcr.io/cirruslabs/macos-golden-gate-xcode:27.2' "$work/log" \
  && grep -qx 'tart delete ghcr.io/cirruslabs/macos-golden-gate-xcode@sha256:abc' "$work/log" \
  && grep -q '^60.0 GB	tart image ghcr.io/cirruslabs/macos-golden-gate-xcode:27.2$' <<< "$run_out"
check "tart: the pulled image's tag and digest are deleted, local images never" $?

fixture
run STUB_NO_GOLDEN=1 STUB_NO_SIMS=1 --
[[ $status -eq 0 ]] && ! grep -q '^tart delete' "$work/log" && ! grep -q 'tart image' "$work/out"
check "tart: without the golden image the pulled images stay" $?
grep -q 'skipping simulators' "$work/out" && [[ ! -e "$work/dd/Old-ccc" && -d "$s1/Library/Caches/com.apple.coresymbolicationd" ]]
check "simulators: no list skips them, the rest still runs" $?

# What cannot be removed is named, not listed or counted; the run goes on.
fixture
chmod 555 "$work/dd"
run STUB_TART_FAIL=1 STUB_SIMCTL_FAIL=1 --
chmod 755 "$work/dd"
[[ $status -eq 0 ]] && grep -q "^gc.sh: could not remove $work/dd/Old-ccc\$" "$work/out" \
  && ! listed "$work/dd/Old-ccc" && [[ -d "$work/dd/Old-ccc" ]]
check "a path that cannot be removed is named on stderr and not listed" $?
[[ ! -e "$s1/Library/Caches/com.apple.coresymbolicationd" ]] && grep -Eq '^freed [0-9.]+ (KB|MB|GB)$' "$work/out"
check "a path that cannot be removed does not stop the rest" $?
grep -q 'tart delete .* failed' "$work/out" && ! grep -q '	tart image' "$work/out" \
  && grep -q 'simctl delete unavailable failed' "$work/out" && ! grep -q '	unavailable simulator' "$work/out"
check "an image or simulator that was not deleted is not counted as freed" $?

fixture
run -- --days 0
[[ $status -eq 0 && ! -e "$work/dd/Live-aaa" && ! -e "$work/dd/Gone-bbb" && -d "$work/dd/ModuleCache.noindex" \
  && -d "$main/packages/Pkg A/.build/coverage" ]]
check "--days 0: every DerivedData folder with a workspace is stale; worktrees still untouched" $?

fixture
old "$work/dd/Live-aaa"
touch "$work/dd/Live-aaa/Build"
run -- --days 30
[[ -d "$work/dd/Live-aaa" && ! -e "$work/dd/Old-ccc" ]]
check "DerivedData: one change inside keeps the folder" $?

fixture
snapshot > "$work/before"
for arguments in "--days" "--days x" "--all"; do
  # shellcheck disable=SC2086
  run -- $arguments
  [[ $status -eq 2 ]] && snapshot | diff -q - "$work/before" > /dev/null
  check "'$arguments' is a usage error, nothing removed" $?
done
run PERCOLATOR_VM_RESULTS_KEEP=0 -- --worktree
[[ $status -eq 0 ]]; check "gc.sh no longer reads the retention knobs (the writers and the daemon apply them)" $?

# MARK: this repo's disk.disposable (#807)

repo=$(cd -- "$here/../.." && pwd)
# `.percolator.json` is JSON5: its comments are whole `//` lines.
rules=$(grep -v '^[[:space:]]*//' "$repo/.percolator.json" | jq -c '.disk.disposable // [] | .[]' 2> "$work/out")
[[ $? -eq 0 && -n "$rules" ]]; check "disk.disposable: the root .percolator.json declares rules" $?
ignored_all=0
while IFS= read -r rule; do
  glob=$(jq -r .glob <<< "$rule")
  # One concrete path the glob matches: a digit class -> 0, any other wildcard -> x.
  sample=$(sed 's/\[0-9\]/0/g; s/[*?]/x/g' <<< "$glob")
  if ! git -C "$repo" check-ignore -q -- "$sample"; then
    echo "not git-ignored: $glob ($sample)" >> "$work/ignored"
    ignored_all=1
  fi
done <<< "$rules"
[[ $ignored_all -eq 0 ]]; status=$?; cp "$work/ignored" "$work/out" 2> /dev/null || : > "$work/out"
check "disk.disposable: every declared glob is git-ignored (the daemon deletes nothing else)" $status
keeps() { jq -rs --arg dir "$1" '[.[] | select(.glob | startswith($dir)) | .keep] | unique | join(",")' <<< "$rules"; }
[[ $(keeps .build/vm-results/) == "$RETENTION_VM_RESULTS_DEFAULT" && $(keeps .build/perf/) == "$RETENTION_PERF_DEFAULT" \
  && $(keeps .build/capture/) == "$RETENTION_CAPTURE_DEFAULT" ]]
status=$?; echo "vm $(keeps .build/vm-results/) perf $(keeps .build/perf/) capture $(keeps .build/capture/)" > "$work/out"
check "disk.disposable: vm-results, perf and capture keep counts are retention.sh's defaults" $status
! jq -r .glob <<< "$rules" | grep -Eq '(^|/)\.build/(vm-derived|perf/DerivedData)(/|$)|^\.build/(arm64|x86_64)|\*\*'
check "disk.disposable: never the VM lane's DerivedData, perf's DerivedData, a plain build; no **" $?

if [[ $failures -gt 0 ]]; then
  echo "$failures failed"
  exit 1
fi
echo "all passed"
