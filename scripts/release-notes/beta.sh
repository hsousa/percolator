#!/usr/bin/env bash
# Snapshot a beta's notes (#1274, ADR 0041): every pending line for the platform (release-notes/next/*.txt), as
# compile.sh would compile them, into release-notes/<platform>/beta/<version>.md. Nothing is consumed: the final
# release compiles the fragments. Lines (NEW/FIXED) absent from the newest earlier beta of the same version lead, as
# "## NEW SINCE BETA <k>".
#
# Usage: scripts/release-notes/beta.sh <platform> <YY.N-beta.K>
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
# shellcheck source=lib.sh
source "$here/lib.sh"

[[ $# -eq 2 ]] || { echo "Usage: scripts/release-notes/beta.sh <platform> <YY.N-beta.K>" >&2; exit 1; }
platform=$1 version=$2
require_platform "$platform"
require_beta_version "$version"

out=$(notes_path "$platform" "$version")
[[ ! -e "$out" ]] || die "release notes for $platform $version already exist: $out"

all=$(platforms | tr '\n' ',' | sed 's/,$//')
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
: > "$stage/NEW"; : > "$stage/FIXED"; : > "$stage/INTERNAL"; : > "$stage/SINCE"

matched=0
shopt -s nullglob
for file in "$next_dir"/*.txt; do
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -n "${line//[[:space:]]/}" ]] || continue
    parse_fragment_line "$line" "$file"
    list_has "${frag_plist:-$all}" "$platform" || continue
    matched=$((matched + 1))
    printf -- '- %s\n' "$frag_text" >> "$stage/$frag_type"
  done < "$file"
done
((matched > 0)) || die "no pending release notes for $platform in $next_dir"

# The newest earlier beta of this version with a snapshot: its public lines are what testers saw already.
marketing=${version%-beta.*} k=${version##*-beta.} previous=0
for file in "$notes_dir/$platform/beta/$marketing"-beta.*.md; do
  j=${file##*-beta.}; j=${j%.md}
  [[ "$j" =~ ^[0-9]+$ ]] && ((10#$j < 10#$k && 10#$j > previous)) && previous=$((10#$j))
done
if ((previous)); then
  awk '/^## / { keep = ($2 == "NEW" || $2 == "FIXED") && NF == 2; next } keep && /^- / { print }' \
    "$notes_dir/$platform/beta/$marketing-beta.$previous.md" > "$stage/seen"
  cat "$stage/NEW" "$stage/FIXED" | grep -v -x -F -f "$stage/seen" > "$stage/SINCE" || true
fi

mkdir -p "$(dirname "$out")"
sep=
{
  if [[ -s "$stage/SINCE" ]]; then printf '## NEW SINCE BETA %s\n' "$previous"; cat "$stage/SINCE"; sep=$'\n'; fi
  for section in NEW FIXED INTERNAL; do
    [[ -s "$stage/$section" ]] || continue
    printf '%s## %s\n' "$sep" "$section"
    cat "$stage/$section"
    sep=$'\n'
  done
} > "$out"
echo "$out"
