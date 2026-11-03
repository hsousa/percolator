#!/usr/bin/env bash
# Write one pending release note to release-notes/next/<ref>.txt as "TYPE[ platforms]: Note. (#N)".
#
# Usage: scripts/release-notes/create.sh <type> [--platform mac,ios] "<note>" <ref>
#   type      NEW, FIXED or INTERNAL (case-insensitive)
#   --platform comma list of platforms from release-notes/platforms; omitted = every platform
#   ref       issue number (becomes "(#N)") or commit hash (becomes "(hash)")
set -euo pipefail

# shellcheck source=lib.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)/lib.sh"

usage() { sed -n '2,7s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; }

type= note= ref= plist= have_platform=0 positional=0
while (($#)); do
  case "$1" in
    --platform) [[ $# -ge 2 ]] || die "--platform needs a list"; plist=$2; have_platform=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *)
      case $positional in
        0) type=$1 ;;
        1) note=$1 ;;
        2) ref=$1 ;;
        *) usage >&2; die "too many arguments" ;;
      esac
      positional=$((positional + 1)) ;;
  esac
  shift
done
((positional == 3)) || { usage >&2; exit 1; }

type=$(echo "$type" | tr '[:lower:]' '[:upper:]')
case "$type" in NEW | FIXED | INTERNAL) ;; *) die "type must be NEW, FIXED or INTERNAL, got '$type'" ;; esac

[[ -n "${note//[[:space:]]/}" ]] || die "empty note"
[[ "$note" != *$'\n'* ]] || die "note must be one line"
[[ "$ref" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "ref must be an issue number or commit hash, got '$ref'"

if ((have_platform)); then
  [[ -n "$plist" && "$plist" != ,* && "$plist" != *, && "$plist" != *,,* ]] || die "bad platform list '$plist'"
  old_ifs=$IFS; IFS=,
  # shellcheck disable=SC2086 # splitting on commas is the point
  set -- $plist
  IFS=$old_ifs
  for p in "$@"; do require_platform "$p"; done
fi

if [[ "$ref" =~ ^[0-9]+$ ]]; then shown="(#$ref)"; else shown="($ref)"; fi
case "${note: -1}" in . | '!' | '?') ;; *) note="$note." ;; esac

out="$next_dir/$ref.txt"
[[ ! -e "$out" ]] || die "release note already exists: $out"

head=$type
((have_platform)) && head="$type $plist"
mkdir -p "$next_dir"
echo "$head: $note $shown" > "$out"
echo "$out"
