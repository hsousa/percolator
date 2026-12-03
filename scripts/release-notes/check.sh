#!/usr/bin/env bash
# Release-note check (#1237; /ptr:done and .github/workflows/release-note.yml): when merge-base(<base>, HEAD)..HEAD
# changes shipped code, a fragment line it adds under release-notes/next/ must list each platform that code ships on.
#   mac:  apps/mac, helpers/, packages/PercolatorCore, packages/PercolatorSlots
#   ios:  apps/ios
#   both: packages/PercolatorProtocol, PercolatorClient, PercolatorUI
# Not counted: tests (*/Tests, */UITests, helpers/browser-host/tests), *.md, project settings (*.xcodeproj,
# *.xcworkspace, *.xcconfig, Package.swift, Package.resolved, .swiftlint.yml), anything else (scripts, docs, website,
# tools, .github, release-notes). A fragment line without a platform list covers every platform.
# Skip: NO_RELEASE_NOTE=1, or a `No-Release-Note: <reason>` trailer on any commit in the range.
#
# Usage: scripts/release-notes/check.sh [--base <ref>]   (default origin/main)
# Exit 0 = covered, nothing shipped changed, or skipped; 1 = a platform lacks a note (named); 2 = bad input.
set -uo pipefail

# shellcheck source=lib.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)/lib.sh"
die() { echo "release-note check: $*" >&2; exit 2; }   # lib's parsers call it: every error here is exit 2

base=origin/main
while (($#)); do
  case "$1" in
    --base) [[ $# -ge 2 ]] || die "--base needs a ref"; base=$2; shift ;;
    -h | --help) sed -n '2,13s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) die "unknown argument '$1' (usage: check.sh [--base <ref>])" ;;
  esac
  shift
done

if [[ "${NO_RELEASE_NOTE:-}" == 1 ]]; then echo "release-note check: skipped (NO_RELEASE_NOTE=1)"; exit 0; fi

g() { git -C "$root" "$@"; }
g rev-parse --verify -q "$base^{commit}" > /dev/null || die "unknown base '$base'"
mb=$(g merge-base "$base" HEAD) || die "no merge-base between '$base' and HEAD"

reason=$(g log --format='%(trailers:key=No-Release-Note,valueonly,unfold)' "$mb..HEAD" | grep -m1 '[^[:space:]]') || reason=
if [[ -n "$reason" ]]; then echo "release-note check: skipped (No-Release-Note: ${reason#"${reason%%[![:space:]]*}"})"; exit 0; fi

# platforms_of <path>: the platforms a changed path ships on (space-separated; empty = not counted).
platforms_of() {
  case "$1" in
    *.md | */Tests/* | */UITests/* | helpers/browser-host/tests/*) ;;
    *.xcodeproj/* | *.xcworkspace/* | *.xcconfig | */Package.swift | */Package.resolved | */.swiftlint.yml) ;;
    apps/mac/* | helpers/* | packages/PercolatorCore/* | packages/PercolatorSlots/*) echo mac ;;
    apps/ios/*) echo ios ;;
    packages/PercolatorProtocol/* | packages/PercolatorClient/* | packages/PercolatorUI/*) echo mac ios ;;
  esac
}

needed=" " example=" "   # " p1 p2 ", and the first path that needs each as "p=path"
paths=$(g diff --no-renames --name-only "$mb" HEAD) || die "git diff failed"
while IFS= read -r path; do
  [[ -n "$path" ]] || continue
  for p in $(platforms_of "$path"); do
    [[ "$needed" == *" $p "* ]] && continue
    needed="$needed$p " example="$example$p=$path "
  done
done <<< "$paths"
if [[ "$needed" == " " ]]; then echo "release-note check: no shipped code changed"; exit 0; fi

# Platforms covered by fragment lines the range adds (an edited line counts as added; deleted fragments don't).
covered=" " file=
diff=$(g diff --no-renames -U0 "$mb" HEAD -- 'release-notes/next/*.txt') || die "git diff failed"
while IFS= read -r line; do
  case "$line" in
    '+++ '*) file=${line#+++ b/} ;;
    '+'*)
      [[ -n "${line#+}" ]] || continue
      parse_fragment_line "${line#+}" "$file"
      if [[ -z "$frag_plist" ]]; then covered="$covered$(platforms | tr '\n' ' ')"; else covered="$covered${frag_plist//,/ } "; fi ;;
  esac
done <<< "$diff"

missing=()
for p in $needed; do
  [[ "$covered" == *" $p "* ]] && continue
  path=${example#* "$p="}; path=${path%% *}
  missing+=("$p (e.g. $path)")
done
if [[ ${#missing[@]} -eq 0 ]]; then echo "release-note check: covered ($(echo $needed | tr ' ' ','))"; exit 0; fi

echo "release-note check: shipped code changed without a release note listing its platform:"
printf '  %s\n' "${missing[@]}"
echo "Add one: scripts/release-notes/create.sh <TYPE> [--platform <list>] \"<note>\" <issue> (/ptr:release-note), commit it."
echo "Nothing a user would notice (refactor, tests): a \`No-Release-Note: <reason>\` commit trailer skips the check."
exit 1
