#!/usr/bin/env bash
# Print the next release version for a platform: YY.N, from the git tags "<platform>/<YY>.<N>".
# First release of the year is YY.1, else the highest N so far plus one. Other platforms' and years' tags are ignored.
# --beta (#1274, ADR 0041): the next beta of that version, YY.N-beta.K, K = the highest "<platform>/YY.N-beta.K" + 1.
# Beta tags never count towards the stable YY.N.
#
# Usage: scripts/release-version.sh <platform> [--beta]
# Env: PERCOLATOR_RELEASE_YEAR (two digits, default: this year), GIT, PERCOLATOR_RELEASE_ROOT
set -euo pipefail

# shellcheck source=release-notes/lib.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)/release-notes/lib.sh"

GIT=${GIT:-git}
usage="Usage: scripts/release-version.sh <platform> [--beta]"
platform= beta=0
while (($#)); do
  case "$1" in
    --beta) beta=1 ;;
    -*) echo "$usage" >&2; exit 1 ;;
    *) [[ -z "$platform" ]] || { echo "$usage" >&2; exit 1; }; platform=$1 ;;
  esac
  shift
done
[[ -n "$platform" ]] || { echo "$usage" >&2; exit 1; }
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
next="$year.$((max + 1))"
((beta)) || { echo "$next"; exit 0; }

k=0
while IFS= read -r tag; do
  b=${tag#"$platform/$next-beta."}
  [[ "$b" =~ ^[0-9]+$ ]] || continue
  b=$((10#$b))
  ((b > k)) && k=$b
done <<< "$tags"
echo "$next-beta.$((k + 1))"
