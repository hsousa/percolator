#!/usr/bin/env bash
# Frees the disk the dev workflow leaves behind (#798). Prints one "<size><TAB><what>" line per item, then the total.
#   scripts/gc.sh [--dry-run] [--days N]   machine-wide; refuses (exit 75) while any xcslot ticket runs or waits
#   scripts/gc.sh --worktree [--dry-run]   this worktree only (/ptr:done runs it on a finished branch); refuses (exit
#                                          75) only while a ticket of this worktree runs or waits
#   --dry-run   remove nothing, print what a real run would
#   --days N    build output untouched for N days is stale (default 14; 0 = all of it)
# A worktree's part:
#   .build/vm-results, .build/perf past retention (scripts/retention.sh: PERCOLATOR_VM_RESULTS_KEEP, PERCOLATOR_PERF_KEEP)
#   .build/bench/*/work (xcslot-bench.sh scratch a --keep-work or killed run left)
#   <package>/.build/{coverage,index-build} (diff-coverage.sh's instrumented build, the editor index) when untouched
#     for --days: worktrees are reused, and a cold instrumented build costs the next issue minutes per package.
#   <package>/.build/diff-coverage (the coverage profile): --worktree always (the branch is done); machine-wide when
#     untouched (another worktree's issue may be between its verify run and `diff-coverage.sh --no-run`).
#   The plain build (.build/<triple>, .build/vm-derived, .build/perf/DerivedData) always stays.
# Machine-wide adds, for every worktree of this repo (`git worktree list`) the part above, and:
#   Xcode DerivedData folders whose info.plist WorkspacePath is gone, or untouched for --days (folders without a
#     readable WorkspacePath, e.g. ModuleCache.noindex, are left alone)
#   the com.apple.coresymbolicationd and PRBPosterExtensionDataStore caches of shut-down ptr-* simulators, and
#     unavailable simulators (`simctl delete unavailable`)
#   pulled Tart OCI images when the golden image exists. During a golden image rebuild (docs/ui-tests-vm.md) this
#     deletes a pulled image not cloned yet: don't run it then.
# The queue check is one look before the first removal: a ticket admitted after it is not seen.
# Sizes are `du`'s (Tart: its list's Size) and the total an upper bound: blocks shared with an APFS clone (a cloned
# VM image, `cp -c` scratch) are not freed. What could not be removed is named on stderr and not counted.
# Exit: 0 (also when single removals failed); 2 usage or a bad retention count; 75 tickets held, nothing removed; 1
# the queue could not be read or jq is missing, nothing removed.
# Environment: PERCOLATOR_VM_IMAGE (default percolator-golden), TART; test hooks GC_ROOT (the worktree), GC_XCSLOT,
# GC_DERIVED_DATA.
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
source "$here/retention.sh"
root=${GC_ROOT:-$(cd -- "$here/.." && pwd)}
xcslot=${GC_XCSLOT:-$here/xcslot}
tart=${TART:-tart}
image=${PERCOLATOR_VM_IMAGE:-percolator-golden}
derived_data=${GC_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData}

usage() { sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//' >&2; }

dry=0 machine=1 days=14
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) dry=1 ;;
    --worktree) machine=0 ;;
    --days)
      days=${2:-}
      [[ "$days" =~ ^[0-9]+$ ]] || { echo "gc.sh: --days needs a number of days, got '$days'" >&2; exit 2; }
      days=$((10#$days))
      shift ;;
    -h | --help) usage; exit 0 ;;
    *) echo "gc.sh: unknown argument '$1'" >&2; usage; exit 2 ;;
  esac
  shift
done
vm_keep=$(retention_keep PERCOLATOR_VM_RESULTS_KEEP 5) || exit 2
perf_keep=$(retention_keep PERCOLATOR_PERF_KEEP 5) || exit 2

total_kb=0
human() { awk -v kb="$1" 'BEGIN { if (kb >= 1048576) printf "%.1f GB", kb / 1048576; else if (kb >= 1024) printf "%.0f MB", kb / 1024; else printf "%d KB", kb }'; }
size_kb() {
  local kb
  kb=$(du -sk "$1" 2> /dev/null | cut -f1) || true
  echo "${kb:-0}"
}
# freed <kb> <what>: one line of the listing, added to the total.
freed() {
  total_kb=$((total_kb + $1))
  printf '%s\t%s\n' "$(human "$1")" "$2"
}
# reclaim <path>: removes it (unless --dry-run) and lists it; a path that would not go is named on stderr, not
# listed, and the run goes on.
reclaim() {
  [[ -n "$1" && (-e "$1" || -L "$1") ]] || return 0
  local kb
  kb=$(size_kb "$1")
  if [[ $dry -eq 0 ]] && ! rm -rf -- "$1" 2> /dev/null; then
    echo "gc.sh: could not remove $1" >&2
    return 0
  fi
  freed "$kb" "$1"
}
# untouched <dir>: nothing in it (two levels deep) changed within --days.
untouched() { [[ -z "$(find "$1" -maxdepth 2 -mtime "-$days" -print -quit 2> /dev/null)" ]]; }

# gc_worktree <root> <own|any>: own = this worktree after its branch is done (its coverage profile goes too).
gc_worktree() {
  local tree=$1 whose=$2 path build name
  while IFS= read -r path; do reclaim "$path"; done \
    < <(stale_vm_results "$tree/.build/vm-results" "$vm_keep"; stale_perf_runs "$tree/.build/perf" "$perf_keep")
  for path in "$tree"/.build/bench/*/work; do reclaim "$path"; done
  for build in "$tree"/packages/*/.build "$tree"/tools/*/.build; do
    for name in coverage diff-coverage index-build; do
      path=$build/$name
      [[ -d "$path" ]] || continue
      [[ "$whose" == own && "$name" == diff-coverage ]] || untouched "$path" || continue
      reclaim "$path"
    done
  done
}

finish() {
  if [[ $dry -eq 1 ]]; then echo "would free $(human "$total_kb")"; else echo "freed $(human "$total_kb")"; fi
  exit 0
}

# Tickets running or waiting: machine-wide any, --worktree those of this worktree (a bench or coverage run here is
# using what would be removed).
command -v jq > /dev/null || { echo "gc.sh: jq not found; nothing removed" >&2; exit 1; }
scope=""
[[ $machine -eq 1 ]] || scope=$(cd -- "$root" && pwd -P)
if ! queue=$("$xcslot" status --json 2> /dev/null) \
  || ! held=$(jq -e --arg scope "$scope" '[.pools[] | (.running + .waiting)[] | (.worktree // "") as $w
      | select($scope == "" or $w == $scope or ($w | startswith($scope + "/")))] | length' <<< "$queue" 2> /dev/null); then
  echo "gc.sh: cannot read the xcslot queue ($xcslot status --json); nothing removed" >&2
  exit 1
fi
if ((held > 0)); then
  echo "gc.sh: $held xcslot ticket(s) running or waiting${scope:+ in $scope} (scripts/xcslot status); nothing removed, retry later" >&2
  exit 75
fi

if [[ $machine -eq 0 ]]; then
  gc_worktree "$root" own
  finish
fi

# MARK: Worktrees

trees=$(git -C "$root" worktree list --porcelain 2> /dev/null | sed -n 's/^worktree //p' || true)
[[ -n "$trees" ]] || trees=$root
while IFS= read -r tree; do
  [[ -d "$tree" ]] || continue
  gc_worktree "$tree" any
done <<< "$trees"

# MARK: DerivedData

for dir in "$derived_data"/*/; do
  dir=${dir%/}
  [[ -f "$dir/info.plist" ]] || continue
  workspace=$(plutil -extract WorkspacePath raw -o - "$dir/info.plist" 2> /dev/null) || continue
  [[ -n "$workspace" ]] || continue
  if [[ ! -e "$workspace" ]] || untouched "$dir"; then reclaim "$dir"; fi
done

# MARK: Simulators

if devices=$(xcrun simctl list devices --json 2> /dev/null) && jq -e '.devices' <<< "$devices" > /dev/null 2>&1; then
  while IFS= read -r data; do
    [[ -d "$data" ]] || continue
    while IFS= read -r cache; do reclaim "$cache"; done \
      < <(find "$data" -maxdepth 8 '(' -name PRBPosterExtensionDataStore -o -name com.apple.coresymbolicationd ')' -prune -print 2> /dev/null)
  done < <(jq -r '.devices[][] | select(.isAvailable != false and .state == "Shutdown")
    | select(.name | startswith("ptr-")) | .dataPath // empty' <<< "$devices")
  gone=$(jq -r '.devices[][] | select(.isAvailable == false) | [.name, .dataPath // ""] | @tsv' <<< "$devices")
  if [[ -n "$gone" ]]; then
    sizes=()
    while IFS=$'\t' read -r name data; do sizes+=("$(size_kb "${data%/data}")"$'\t'"$name"); done <<< "$gone"
    if [[ $dry -eq 0 ]] && ! xcrun simctl delete unavailable > /dev/null 2>&1; then
      echo "gc.sh: simctl delete unavailable failed" >&2
    else
      for entry in "${sizes[@]}"; do freed "${entry%%$'\t'*}" "unavailable simulator ${entry#*$'\t'}"; done
    fi
  fi
else
  echo "gc.sh: no simulator list (xcrun simctl), skipping simulators" >&2
fi

# MARK: Tart

# `tart list`: Source Name Disk <unit> Size <unit> …; a pulled image has a row per tag and one per digest (same data:
# only the tag's size is counted).
if command -v "$tart" > /dev/null && images=$("$tart" list 2> /dev/null) \
  && awk -v image="$image" '$1 == "local" && $2 == image { found = 1 } END { exit !found }' <<< "$images"; then
  while IFS=$'\t' read -r name size unit; do
    kb=0
    if [[ "$name" != *@* && "$size" =~ ^[0-9]+$ ]]; then
      case "$unit" in GB) kb=$((size * 1048576)) ;; MB) kb=$((size * 1024)) ;; esac
    fi
    if [[ $dry -eq 0 ]] && ! "$tart" delete "$name" > /dev/null 2>&1; then
      echo "gc.sh: tart delete $name failed" >&2
      continue
    fi
    freed "$kb" "tart image $name"
  done < <(awk 'tolower($1) == "oci" { print $2 "\t" $5 "\t" $6 }' <<< "$images")
fi

finish
