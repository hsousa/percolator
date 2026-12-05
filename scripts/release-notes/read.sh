#!/usr/bin/env bash
# Print a platform's compiled release notes. Public (default): NEW and FIXED sections only, trailing issue refs
# stripped. With "private": the whole file as stored. A beta (YY.N-beta.K, #1274) reads its snapshot in <platform>/beta/.
#
# Usage: scripts/release-notes/read.sh <platform> <version> [private]
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
# shellcheck source=lib.sh
source "$here/lib.sh"

[[ $# -ge 2 && $# -le 3 ]] || { echo "Usage: scripts/release-notes/read.sh <platform> <version> [private]" >&2; exit 1; }
platform=$1 version=$2 mode=${3:-}
[[ -z "$mode" || "$mode" == private ]] || die "third argument must be 'private', got '$mode'"
require_platform "$platform"
require_any_version "$version"

file=$(notes_path "$platform" "$version")
[[ -f "$file" ]] || die "no release notes for $platform $version at $file"

if [[ "$mode" == private ]]; then
  cat "$file"
  exit 0
fi

awk '
  /^## / { keep = ($2 == "NEW" || $2 == "FIXED"); if (keep) { if (printed) print ""; printed = 1; print } ; next }
  /^[[:space:]]*$/ { keep = 0; next }
  keep { print }
' "$file" | "$here/strip-refs.sh"
