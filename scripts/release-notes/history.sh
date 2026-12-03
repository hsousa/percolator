#!/usr/bin/env bash
# Print a release's public notes with the same year's earlier releases' (#1235): Sparkle shows only the newest appcast
# item's notes, so an update from 26.1 straight to 26.3 would never show 26.2's. Output: read.sh's text for <version>,
# then "## Earlier in YY.x" with up to $max_earlier earlier YY.* releases, newest first, each "### <v>" with its
# sections as "#### New" / "#### Fixed". Releases with no public text are skipped; nothing public = empty output.
# The appcast and the GitHub Release use it (scripts/release.sh, mac); the website keeps read.sh, one section per version.
#
# Usage: scripts/release-notes/history.sh <platform> <version>
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
# shellcheck source=lib.sh
source "$here/lib.sh"

max_earlier=5

[[ $# -eq 2 ]] || { echo "Usage: scripts/release-notes/history.sh <platform> <version>" >&2; exit 1; }
platform=$1 version=$2
require_platform "$platform"
require_version "$version"

own=$("$here/read.sh" "$platform" "$version")
year=${version%%.*}

# The year's versions newest first (YY.N.P after YY.N), then only those after (older than) this one.
earlier=$(
  shopt -s nullglob
  for file in "$notes_dir/$platform/$year".*.md; do
    v=${file##*/}; v=${v%.md}
    if [[ "$v" =~ ^[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]]; then printf '%s\n' "$v"; fi # (an `&&` failing last fails the pipe)
  done | sort -t. -k2,2nr -k3,3nr | awk -v v="$version" 'seen { print } $0 == v { seen = 1 }'
)

history= count=0
while IFS= read -r v; do
  ((count < max_earlier)) || break
  [[ -n "$v" ]] || continue
  text=$("$here/read.sh" "$platform" "$v")
  [[ -n "$text" ]] || continue
  text=$(sed -e 's/^## NEW$/#### New/' -e 's/^## FIXED$/#### Fixed/' <<< "$text")
  history+=$'\n\n'"### $v"$'\n'"$text"
  count=$((count + 1))
done <<< "$earlier"

out=$own
[[ -z "$history" ]] || out+="${own:+$'\n\n'}## Earlier in $year.x$history"
[[ -z "$out" ]] || printf '%s\n' "$out"
