#!/usr/bin/env bash
# Frees the disk the dev workflow leaves behind (#798). Prints one "<size><TAB><what>" line per item, then the total.
#   scripts/gc.sh [--dry-run] [--days N]   machine-wide; refuses (exit 75) while any xcslot ticket runs or waits
#   scripts/gc.sh --worktree [--dry-run]   this worktree only (/ptr:done runs it on a finished branch); refuses (exit
#                                          75) only while a ticket of this worktree runs or waits
#   --dry-run   remove nothing, print what a real run would
#   --days N    DerivedData untouched for N days is stale (default 14; 0 = all of it)
# What the daemon doesn't cover (#807). Inside worktrees it prunes per the root .percolator.json disk.disposable (run
# output past retention, bench scratch, coverage builds, indexes and profiles untouched for 14 days) and deletes
# DerivedData whose workspace is gone (#802); this script never touches a worktree's files but for:
#   --worktree: <package>/.build/diff-coverage (the coverage profile; the branch is done). Nothing else.
# Machine-wide:
#   Xcode DerivedData folders untouched for --days (folders without a readable WorkspacePath, e.g.
#     ModuleCache.noindex, are left alone)
#   the com.apple.coresymbolicationd and PRBPosterExtensionDataStore caches of shut-down ptr-* simulators, and
#     unavailable simulators (`simctl delete unavailable`)
#   pulled Tart OCI images when the golden image exists. During a golden image rebuild (docs/ui-tests-vm.md) this
#     deletes a pulled image not cloned yet: don't run it then.
# The queue check is one look before the first removal: a ticket admitted after it is not seen.
# Sizes are `du`'s (Tart: its list's Size) and the total an upper bound: blocks shared with an APFS clone (a cloned
# VM image, `cp -c` scratch) are not freed. What could not be removed is named on stderr and not counted.
# Exit: 0 (also when single removals failed); 2 usage; 75 tickets held, nothing removed; 1 the queue could not be
# read or jq is missing, nothing removed.
# Environment: PERCOLATOR_VM_IMAGE (default percolator-golden), TART; test hooks GC_ROOT (the worktree), GC_XCSLOT,
# GC_DERIVED_DATA.
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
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

# gc_worktree <root>: this worktree after its branch is done.
gc_worktree() {
  local path
  for path in "$1"/packages/*/.build/diff-coverage "$1"/tools/*/.build/diff-coverage; do
    [[ -d "$path" ]] && reclaim "$path"
  done
  return 0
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
  gc_worktree "$root"
  finish
fi

# MARK: DerivedData

# A gone workspace alone is no reason (#807): the daemon deletes those inside its roots (#802), and a machine-wide
# orphan may be another tool's (ADR 0017); untouched for --days still goes.

for dir in "$derived_data"/*/; do
  dir=${dir%/}
  [[ -f "$dir/info.plist" ]] || continue
  workspace=$(plutil -extract WorkspacePath raw -o - "$dir/info.plist" 2> /dev/null) || continue
  [[ -n "$workspace" ]] || continue
  if untouched "$dir"; then reclaim "$dir"; fi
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
