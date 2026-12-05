#!/usr/bin/env bash
# Compile a platform's pending notes (release-notes/next/*.txt, lines "TYPE[ p1,p2]: text") into
# release-notes/<platform>/<version>.md, then remove the platform from the consumed lines. A line with no platform list
# means every platform; a line left with no platforms is dropped, a file left with no lines is deleted.
#
# Usage: scripts/release-notes/compile.sh <platform> [version] [--at <rev>]
#   version defaults to scripts/release-version.sh <platform>
#   --at <rev> (#1274, a promoted beta): consume only the lines (by type and text, whatever their platform list is now)
#   that release-notes/next/<same file> held at <rev>; later ones stay pending.
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
# shellcheck source=lib.sh
source "$here/lib.sh"

usage="Usage: scripts/release-notes/compile.sh <platform> [version] [--at <rev>]"
args=() at=
while (($#)); do
  case "$1" in
    --at) [[ $# -ge 2 ]] || { echo "$usage" >&2; exit 1; }; at=$2; shift ;;
    -*) echo "$usage" >&2; exit 1 ;;
    *) args+=("$1") ;;
  esac
  shift
done
[[ ${#args[@]} -ge 1 && ${#args[@]} -le 2 ]] || { echo "$usage" >&2; exit 1; }
platform=${args[0]}
require_platform "$platform"
version=${args[1]:-$("$here/../release-version.sh" "$platform")}
require_version "$version"
if [[ -n "$at" ]]; then
  "${GIT:-git}" -C "$root" rev-parse -q --verify "$at^{commit}" > /dev/null || die "no commit $at in $root"
fi
present_at() { # present_at <file> <type> <text>: the fragment held that line at $at (any platform list); always without --at
  [[ -n "$at" ]] || return 0
  local old
  old=$("${GIT:-git}" -C "$root" show "$at:${1#"$root/"}" 2> /dev/null) || return 1
  while IFS= read -r old_line || [[ -n "$old_line" ]]; do
    [[ -n "${old_line//[[:space:]]/}" ]] || continue
    parse_fragment_line "$old_line" "$1@$at"
    [[ "$frag_type" == "$2" && "$frag_text" == "$3" ]] && return 0
  done <<< "$old"
  return 1
}

out="$notes_dir/$platform/$version.md"
[[ ! -e "$out" ]] || die "release notes for $platform $version already exist: $out"

all=$(platforms | tr '\n' ',' | sed 's/,$//')
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
: > "$stage/NEW"; : > "$stage/FIXED"; : > "$stage/INTERNAL"
# Per note file n: $stage/new.n = its rewritten lines, $stage/file.n = its path (both only when a line was consumed).

matched=0 n=0
shopt -s nullglob
for file in "$next_dir"/*.txt; do
  n=$((n + 1))
  changed=0
  : > "$stage/new.$n"
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -n "${line//[[:space:]]/}" ]] || continue
    parse_fragment_line "$line" "$file"
    line=$frag_line type=$frag_type plist=$frag_plist text=$frag_text
    effective=${plist:-$all}
    if ! list_has "$effective" "$platform" || ! present_at "$file" "$type" "$text"; then
      printf '%s\n' "$line" >> "$stage/new.$n"
      continue
    fi
    matched=$((matched + 1))
    changed=1
    printf -- '- %s\n' "$text" >> "$stage/$type"
    rest=
    old_ifs=$IFS; IFS=,
    for p in $effective; do
      [[ "$p" == "$platform" ]] && continue
      rest=${rest:+$rest,}$p
    done
    IFS=$old_ifs
    if [[ -n "$rest" ]]; then
      printf '%s %s: %s\n' "$type" "$rest" "$text" >> "$stage/new.$n"
    fi
  done < "$file"
  if ((changed)); then printf '%s\n' "$file" > "$stage/file.$n"; else rm -f "$stage/new.$n"; fi
done

((matched > 0)) || die "no pending release notes for $platform in $next_dir"

mkdir -p "$notes_dir/$platform"
sep=
{
  for section in NEW FIXED INTERNAL; do
    [[ -s "$stage/$section" ]] || continue
    printf '%s## %s\n' "$sep" "$section"
    cat "$stage/$section"
    sep=$'\n'
  done
} > "$out"

# Apply the rewrites only after the output exists.
for staged in "$stage"/file.*; do
  idx=${staged##*/file.}
  target=$(cat "$staged")
  if [[ -s "$stage/new.$idx" ]]; then cp "$stage/new.$idx" "$target"; else rm -f "$target"; fi
done

echo "$out"
