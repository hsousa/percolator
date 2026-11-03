#!/usr/bin/env bash
# Print the next release version for a platform: YY.N, from the git tags "<platform>/<YY>.<N>".
# First release of the year is YY.1, else the highest N so far plus one. Other platforms' and years' tags are ignored.
#
# Usage: scripts/release-version.sh <platform>
# Env: PERCOLATOR_RELEASE_YEAR (two digits, default: this year), GIT, PERCOLATOR_RELEASE_ROOT
set -euo pipefail

# shellcheck source=release-notes/lib.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)/release-notes/lib.sh"

GIT=${GIT:-git}
platform=${1:-}
[[ $# -eq 1 && -n "$platform" ]] || { echo "Usage: scripts/release-version.sh <platform>" >&2; exit 1; }
require_platform "$platform"

year=${PERCOLATOR_RELEASE_YEAR:-$(date +%y)}
[[ "$year" =~ ^[0-9]{2}$ ]] || die "year must be two digits, got '$year'"

max=0
tags=$("$GIT" -C "$root" tag --list "$platform/$year.*") || die "can't list tags in $root"
while IFS= read -r tag; do
  n=${tag#"$platform/$year."}
  [[ "$n" =~ ^[0-9]+$ ]] || continue
  n=$((10#$n))
  ((n > max)) && max=$n
done <<< "$tags"

echo "$year.$((max + 1))"
