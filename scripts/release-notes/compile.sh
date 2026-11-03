#!/usr/bin/env bash
# Compile a platform's pending notes (release-notes/next/*.txt, lines "TYPE[ p1,p2]: text") into
# release-notes/<platform>/<version>.md, then remove the platform from the consumed lines. A line with no platform list
# means every platform; a line left with no platforms is dropped, a file left with no lines is deleted.
#
# Usage: scripts/release-notes/compile.sh <platform> [version]
#   version defaults to scripts/release-version.sh <platform>
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
# shellcheck source=lib.sh
source "$here/lib.sh"

[[ $# -ge 1 && $# -le 2 ]] || { echo "Usage: scripts/release-notes/compile.sh <platform> [version]" >&2; exit 1; }
platform=$1
require_platform "$platform"
version=${2:-$("$here/../release-version.sh" "$platform")}
[[ "$version" =~ ^[0-9]+\.[0-9]+$ ]] || die "version must be YY.N, got '$version'"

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
    if ! list_has "$effective" "$platform"; then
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
