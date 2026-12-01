#!/usr/bin/env bash
# Shared by scripts/release-notes/*.sh and scripts/release-version.sh (sourced, not run).
# PERCOLATOR_RELEASE_ROOT overrides the repo root (scripts/tests/test-release-notes.sh runs against a throwaway repo).

root=${PERCOLATOR_RELEASE_ROOT:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." &> /dev/null && pwd)}
notes_dir="$root/release-notes"
next_dir="$notes_dir/next"

die() { echo "error: $*" >&2; exit 1; }

# platforms: one name per line from release-notes/platforms (blank lines ignored).
platforms() {
  [[ -f "$notes_dir/platforms" ]] || die "no platform list at $notes_dir/platforms"
  tr -d ' \t\r' < "$notes_dir/platforms" | grep -v '^$' || true
}

# require_platform <name>: die unless it is listed in release-notes/platforms.
require_platform() {
  local p
  while IFS= read -r p; do [[ "$p" == "$1" ]] && return 0; done < <(platforms)
  die "unknown platform '$1' (known: $(platforms | tr '\n' ' ' | sed 's/ $//'))"
}

# require_version <version>: die unless it is YY.N or a patch YY.N.P (P >= 1).
require_version() {
  [[ "$1" =~ ^[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]] || die "version must be YY.N or YY.N.P (P >= 1), got '$1'"
}

# list_has <comma-list> <platform>
list_has() { [[ ",$1," == *",$2,"* ]]; }

# parse_fragment_line <line> <file>: parse one fragment line "TYPE[ p1,p2]: text" (a trailing CR is dropped); dies naming
# the file on a malformed line, a type other than NEW|FIXED|INTERNAL, or a platform not in release-notes/platforms.
# Sets frag_line (CR stripped), frag_type, frag_plist (empty = every platform), frag_text. Call it directly, not in $(…).
parse_fragment_line() {
  local line=${1%$'\r'} p
  [[ "$line" =~ ^([A-Z]+)(\ ([a-z0-9,]+))?:\ (.+)$ ]] || die "malformed line in $2: $line"
  frag_line=$line frag_type=${BASH_REMATCH[1]} frag_plist=${BASH_REMATCH[3]} frag_text=${BASH_REMATCH[4]}
  case "$frag_type" in NEW | FIXED | INTERNAL) ;; *) die "unknown type '$frag_type' in $2: $line" ;; esac
  if [[ -n "$frag_plist" ]]; then
    local old_ifs=$IFS
    IFS=,
    for p in $frag_plist; do IFS=$old_ifs; require_platform "$p"; IFS=,; done
    IFS=$old_ifs
  fi
}
