#!/usr/bin/env bash
# Release the Mac app from this Mac to GitHub Releases (#207). One-time setup and the flow: docs/releasing.md.
#
# Usage:
#   scripts/release.sh mac [--version <v>]   release the next version (scripts/release-version.sh mac), or <v>
#                                            (YY.N, or YY.N.P for a patch): preflight gates, notes review, local
#                                            release commit + tag mac/<v>, build, sign, notarize, staple, check, then
#                                            push main and the tag, upload to a draft GitHub Release and publish it
#   scripts/release.sh mac --dry-run         every gate and the whole build, then drop the release commit and tag
#   scripts/release.sh mac --notes-approved  the notes a run without a terminal compiled (exit 3) are approved
# A re-run of a tagged version (HEAD tagged mac/<v>, or --version <v>) never rebuilds: it pushes and uploads what that
# build verified, sending only what's missing, then publishes. Exit 3 = the notes wait for the person's OK.
#
# Every tool is overridable by env (XCODEBUILD, CODESIGN, XCRUN, DITTO, HDIUTIL, SPCTL, SECURITY, PLISTBUDDY, CURL,
# GIT, GH, SPARKLE_BIN, DSYMS = scripts/dsyms), as are PERCOLATOR_RELEASE_ROOT, PERCOLATOR_RELEASE_YEAR,
# PERCOLATOR_RELEASE_REPO, PERCOLATOR_NOTARY_PROFILE, PERCOLATOR_RELEASE_NOW (epoch seconds), PERCOLATOR_RELEASE_SLEEP,
# PERCOLATOR_RELEASE_ATTEMPTS and PERCOLATOR_RELEASE_CI_POLLS (scripts/tests/test-release.sh runs it against stubs).
set -euo pipefail
export NO_COLOR=1

root=${PERCOLATOR_RELEASE_ROOT:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)}
team=${PERCOLATOR_TEAM:-THP5S299RN}
profile=${PERCOLATOR_NOTARY_PROFILE:-percolator-notary}
repo=${PERCOLATOR_RELEASE_REPO:-hsousa/percolator}
# Baked into every build, never changes: a redirect rule sends it to the latest GitHub Release's asset.
feed=${PERCOLATOR_FEED_URL:-https://percolator.updates.butitworks.com/appcast.xml}
ci_workflow=${PERCOLATOR_CI_WORKFLOW:-CI}
ci_polls=${PERCOLATOR_RELEASE_CI_POLLS:-40}
now=${PERCOLATOR_RELEASE_NOW:-$(date +%s)}
release_root="$root/build/release"
archives="$release_root/archives" # earlier releases' zips, generate_appcast's delta sources (#1145)
delta_count=3
proto=packages/PercolatorProtocol/Sources/PercolatorProtocol/ProtocolVersion.swift

XCODEBUILD=${XCODEBUILD:-xcodebuild}
CODESIGN=${CODESIGN:-codesign}
XCRUN=${XCRUN:-xcrun}
DITTO=${DITTO:-ditto}
HDIUTIL=${HDIUTIL:-hdiutil}
SPCTL=${SPCTL:-spctl}
SECURITY=${SECURITY:-security}
PLISTBUDDY=${PLISTBUDDY:-/usr/libexec/PlistBuddy}
CURL=${CURL:-curl}
GIT=${GIT:-git}
GH=${GH:-gh}
SPARKLE_BIN=${SPARKLE_BIN:-$release_root/SourcePackages/artifacts/sparkle/Sparkle/bin}
gh_attempts=${PERCOLATOR_RELEASE_ATTEMPTS:-5}
gh_sleep=${PERCOLATOR_RELEASE_SLEEP:-sleep}

die() { echo "error: $*" >&2; exit 1; }
step() { echo "==> $*"; }
usage() { sed -n '2,18s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; }

platform= version= dry_run=0 notes_approved=0
while (($#)); do
  case "$1" in
    --version) [[ $# -ge 2 ]] || die "--version needs a value"; version=$2; shift ;;
    --dry-run) dry_run=1 ;;
    --notes-approved) notes_approved=1 ;;
    -h | --help) usage; exit 0 ;;
    -*) die "unknown option $1" ;;
    *) [[ -z "$platform" ]] || die "unexpected argument $1 (the version is --version <v>)"; platform=$1 ;;
  esac
  shift
done
case "$platform" in
  mac) ;;
  ios) die "iOS releases aren't scripted yet (#440)" ;;
  "") die "which app? scripts/release.sh mac [--version <v>]" ;;
  *) die "unknown app '$platform' (mac)" ;;
esac

# Helpers (version, notes, GitHub) come from this script's own directory; the tags and notes they read are root's.
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
DSYMS=${DSYMS:-$here/dsyms}
export PERCOLATOR_RELEASE_ROOT=$root GIT
# shellcheck source=release-notes/lib.sh
source "$here/release-notes/lib.sh"
# shellcheck source=github-release.sh
source "$here/github-release.sh"

g() { "$GIT" -C "$root" "$@"; }
short() { g rev-parse --short "$1"; }
version_gt() { # version_gt <a> <b>: a > b, comparing dotted numbers component by component
  local -a x y
  local i n a b
  IFS=. read -r -a x <<< "$1"; IFS=. read -r -a y <<< "$2"
  n=${#x[@]}; ((${#y[@]} > n)) && n=${#y[@]}
  for ((i = 0; i < n; i++)); do
    a=$((10#${x[i]:-0})); b=$((10#${y[i]:-0}))
    ((a != b)) && { ((a > b)); return; }
  done
  return 1
}
newest_tag() { # newest_tag <platform>: its tag of the highest version, nothing when it has none
  local t v best= tags
  tags=$(g tag --list "$1/*")
  while IFS= read -r t; do
    v=${t#"$1/"}
    [[ "$v" =~ ^[0-9]+(\.[0-9]+)*$ ]] || continue
    if [[ -z "$best" ]] || version_gt "$v" "${best#"$1/"}"; then best=$t; fi
  done <<< "$tags"
  echo "$best"
}
protocol_value() { # protocol_value <rev> <current|minimumPeer>: the constant as ProtocolVersion.swift at <rev> writes it
  local source
  source=$(g show "$1:$proto" 2> /dev/null) || return 0
  awk -v n="$2" '$0 ~ "^[[:space:]]*public static let " n " = " { sub(".* " n " = ", ""); sub(/[^A-Za-z0-9_].*/, ""); print; exit }' <<< "$source"
}

# Exit: a release commit and tag not yet pushed are dropped (the compiled notes stay in the tree for the next run).
release_commit= base= rollback_armed=0 fetched=
rollback() {
  g tag -d "$tag" > /dev/null 2>&1 || true
  # (No release commit yet = the commit itself failed: its staged changes are undone the same way.)
  if [[ -z "$release_commit" || "$(g rev-parse HEAD)" == "$release_commit" ]]; then
    g reset -q "$base"
    g checkout -q "$base" -- apps/mac/Config/Project.xcconfig
  fi
  rm -f "$work/built"
  if ((dry_run)); then
    echo "dry run: dropped the release commit and $tag"
    if ((${compiled_now:-0})); then echo "The notes it compiled wait in release-notes/ for review (or: git checkout -- release-notes && git clean -fd release-notes)"; fi
    return
  fi
  echo "Dropped the release commit and $tag (nothing was pushed). Compiled notes stay in release-notes/: re-run to" \
    "release, or discard them with: git checkout -- release-notes && git clean -fd release-notes" >&2
}
on_exit() {
  if ((rollback_armed)); then rollback; fi
  if [[ -n "$fetched" ]]; then rm -rf "$fetched"; fi
}
trap on_exit EXIT
trap 'exit 130' INT TERM HUP

# push_release: push main and the tag together. A failed push keeps them when origin/main hasn't moved (a re-run
# pushes), drops them when it has (the build is of a commit that can't land).
push_release() {
  step "Pushing main and $tag"
  if g push -q --atomic origin "$release_commit:refs/heads/main" "refs/tags/$tag"; then rollback_armed=0; return; fi
  g fetch -q origin main || true
  local now_main
  now_main=$(g rev-parse origin/main 2> /dev/null || true)
  if [[ "$now_main" == "$release_commit" && -n "$(g ls-remote --tags origin "refs/tags/$tag" 2> /dev/null)" ]]; then
    rollback_armed=0; return # it landed; the error came after
  fi
  if [[ "$now_main" == "$base" ]]; then
    rollback_armed=0
    die "pushing failed; the release commit and $tag stay local: re-run scripts/release.sh mac to push and publish"
  fi
  die "origin/main moved since the preflight ($(short "$base") -> ${now_main:0:9}); release again from the new main"
}

# publish_release: a draft GitHub Release of the tag holding every built asset (checked by digest), then published as
# latest. Re-runs send only what's missing.
publish_release() {
  local found id draft count latest
  step "Drafting the GitHub Release $tag on $repo"
  found=$(gh_releases_tagged "$repo" "$tag") || die "can't list the releases of $repo (gh auth status?)"
  if [[ -z "$found" ]]; then
    # Never retried blindly: a create that failed after GitHub made it would leave two drafts.
    "$GH" release create "$tag" --repo "$repo" --draft --verify-tag --title "Percolator $version" \
      --notes-file "$work/release-notes.md" > /dev/null || echo "warning: creating the draft failed; checking whether it exists" >&2
    # GitHub's release list shows a new draft only after a few seconds.
    for ((try = 1; try <= gh_attempts; try++)); do
      found=$(gh_releases_tagged "$repo" "$tag") || die "can't list the releases of $repo"
      [[ -z "$found" && try -lt gh_attempts ]] || break
      "$gh_sleep" $((1 << try))
    done
    [[ -n "$found" ]] || die "can't create the release $tag in $repo; re-run to retry"
  fi
  count=$(grep -c . <<< "$found")
  ((count == 1)) || die "$repo has $count releases for $tag (ids $(cut -d' ' -f1 <<< "$found" | tr '\n' ' ')); delete the extra drafts"
  read -r id draft <<< "$found"
  step "Uploading the assets"
  gh_upload_assets "$repo" "$tag" "$id" "$work/assets" "$work/assets.sha256" || die "the upload isn't complete; re-run to send what's missing"
  if [[ "$draft" == true ]]; then
    step "Publishing $tag"
    gh_retry "$GH" api -X PATCH "repos/$repo/releases/$id" -F draft=false -f make_latest=true > /dev/null ||
      die "publishing $tag failed; re-run to retry"
  fi
  latest=$(gh_retry "$GH" api "repos/$repo/releases/latest" --jq .tag_name) || die "can't read the latest release of $repo"
  [[ "$latest" == "$tag" ]] || die "published, but the latest release of $repo is '$latest', not $tag (gh release edit $tag --latest)"
  echo
  echo "Published Percolator $version:"
  echo "  release   https://github.com/$repo/releases/tag/$tag"
  echo "  appcast   $feed"
  echo "  download  ${feed%/*}/Percolator.dmg"
}

# resume: the tag exists. Push and publish what its build verified; never rebuild.
resume() {
  local found sha name
  release_commit=$(g rev-parse "$tag^{commit}")
  base=$(g rev-parse "$release_commit^")
  command -v "$GH" > /dev/null || die "$GH not found"
  found=$(gh_releases_tagged "$repo" "$tag") || die "can't list the releases of $repo (gh auth status?)"
  if [[ -n "$found" && "$found" != *true* && "$(grep -c . <<< "$found")" == 1 ]]; then
    echo "Percolator $version is already published: https://github.com/$repo/releases/tag/$tag"
    exit 0
  fi
  [[ -f "$work/built" && "$(cat "$work/built")" == "$release_commit" && -f "$work/assets.sha256" ]] ||
    die "the tag $tag exists, but $work holds no verified build of it, and publishing never rebuilds. If it isn't" \
      "pushed, drop it (git tag -d $tag, and git reset --hard $tag^ when HEAD is its release commit) and release again"
  while read -r sha name; do
    [[ -n "$name" ]] || continue
    [[ -f "$work/assets/$name" && "$(gh_sha256 "$work/assets/$name")" == "$sha" ]] ||
      die "$work/assets/$name isn't the file the build verified; release a new version"
  done < "$work/assets.sha256"
  echo "Resuming Percolator $version: built and verified at $(short "$release_commit")"
  if [[ -z "$(g ls-remote --tags origin "refs/tags/$tag" 2> /dev/null)" ]]; then
    g fetch -q origin main || die "can't fetch origin main"
    if [[ "$(g rev-parse origin/main)" != "$base" ]]; then
      rollback_armed=1 # the unpushed tag can never land; HEAD is reset only when it is the release commit
      die "origin/main moved since $tag was built; release again from the new main"
    fi
    rollback_armed=1
    push_release
  fi
  publish_release
  exit 0
}

# Which version: a tagged HEAD resumes its release (the highest version tagged there); else the next one, counting
# origin's tags too.
g fetch -q --tags origin main || die "can't fetch origin main"
if [[ -z "$version" ]]; then
  at_head=
  while IFS= read -r t; do
    [[ "${t#mac/}" =~ ^[0-9]+(\.[0-9]+)*$ ]] || continue
    if [[ -z "$at_head" ]] || version_gt "${t#mac/}" "${at_head#mac/}"; then at_head=$t; fi
  done <<< "$(g tag --points-at HEAD --list 'mac/*')"
  if [[ -n "$at_head" ]]; then version=${at_head#mac/}; else
    version=$("$here/release-version.sh" mac) || die "can't work out the next version"
  fi
fi
require_version "$version"
tag="mac/$version"
work="$release_root/$version"
echo "Releasing Percolator $version"
if g rev-parse -q --verify "refs/tags/$tag" > /dev/null; then
  ((dry_run == 0)) || die "the tag $tag already exists"
  resume
fi

# 1. Preflight
tools=("$XCODEBUILD" "$XCRUN" "$CODESIGN" "$DITTO" "$HDIUTIL" "$SPCTL" "$SECURITY" "$PLISTBUDDY" "$CURL" "$GIT" "$GH")
for tool in "${tools[@]}"; do
  command -v "$tool" > /dev/null || die "$tool not found"
done
notes_rel="release-notes/mac/$version.md"
notes_file="$root/$notes_rel"
# Clean, except the notes an earlier run compiled and left for review (exit 3): only release-notes/, this version's file
# among them.
# What compile.sh leaves: this version's new notes file, and existing fragments rewritten or deleted. Nothing else.
tree=$(g status --porcelain --untracked-files=all)
notes_waiting=0
if [[ -n "$tree" ]]; then
  other=$(grep -v -x -F "?? $notes_rel" <<< "$tree" | grep -v -E '^ [MD] release-notes/next/[^/]+\.txt$' || true)
  if [[ -z "$other" ]] && grep -q -x -F "?? $notes_rel" <<< "$tree"; then notes_waiting=1; else
    die "the git tree isn't clean; commit or stash first:"$'\n'"$tree"
  fi
fi
((notes_approved == 0 || notes_waiting)) ||
  die "--notes-approved only approves notes an earlier run compiled and left for review ($notes_rel isn't waiting)"
base=$(g rev-parse HEAD)
[[ "$base" == "$(g rev-parse origin/main)" ]] ||
  die "HEAD ($(short HEAD)) isn't origin/main ($(short origin/main)): release from main, level with origin"
while IFS= read -r released; do
  [[ -n "$released" ]] || continue
  v=${released#mac/}
  [[ "$v" =~ ^[0-9]+(\.[0-9]+)*$ ]] || continue
  version_gt "$version" "$v" || die "version $version isn't greater than the released $released"
done <<< "$(g tag --list 'mac/*')"

# The version the release commit writes: exactly one unconditional MARKETING_VERSION line in the Mac project's xcconfig.
version_config="$root/apps/mac/Config/Project.xcconfig"
[[ "$(grep -c '^[[:space:]]*MARKETING_VERSION[^A-Za-z0-9_]' "$version_config" || true)" == 1 ]] &&
  grep -q '^[[:space:]]*MARKETING_VERSION[[:space:]]*=' "$version_config" ||
  die "apps/mac/Config/Project.xcconfig needs exactly one MARKETING_VERSION line, unconditional"

# Protocol window (ADR 0036): a frozen floor, no higher than the newest iOS release's current; raised only to a version
# an iOS release shipped at least 90 days ago (TestFlight builds expire after 90 days).
current=$(protocol_value HEAD current)
floor=$(protocol_value HEAD minimumPeer)
[[ "$current" =~ ^[0-9]+$ ]] || die "can't read ProtocolVersion.current from $proto"
[[ "$floor" =~ ^[0-9]+$ ]] ||
  die "ProtocolVersion.minimumPeer is '$floor', not a frozen number: the first public release freezes the floor" \
    "(ADR 0036): set it to $current, keep ProtocolFloorGoldens' set for $current, commit, then release"
((floor <= current)) || die "ProtocolVersion.minimumPeer $floor is above current $current"
ios_tag=$(newest_tag ios)
if [[ -n "$ios_tag" ]]; then
  ios_current=$(protocol_value "$ios_tag" current)
  [[ "$ios_current" =~ ^[0-9]+$ ]] || die "can't read ProtocolVersion.current at $ios_tag"
  ((floor <= ios_current)) ||
    die "minimumPeer $floor is above $ios_tag's protocol $ios_current: that iOS app couldn't connect (ADR 0036)"
fi
previous=$(newest_tag mac)
if [[ -n "$previous" ]]; then
  previous_floor=$(protocol_value "$previous" minimumPeer)
  # `= current`, or no minimumPeer at all (before the window: exact match), is that release's current.
  [[ -n "$previous_floor" && "$previous_floor" != current ]] || previous_floor=$(protocol_value "$previous" current)
  if [[ "$previous_floor" =~ ^[0-9]+$ ]] && ((floor > previous_floor)); then
    shipped=
    while read -r t date; do
      [[ -n "$t" ]] || continue
      v=$(protocol_value "$t" current)
      [[ "$v" =~ ^[0-9]+$ ]] || continue
      if ((v >= floor && date <= now - 90 * 86400)); then shipped=$t; fi
    done <<< "$(g for-each-ref --format='%(refname:short) %(creatordate:unix)' 'refs/tags/ios/*')"
    [[ -n "$shipped" ]] ||
      die "minimumPeer rises from $previous_floor ($previous) to $floor, but no iOS release speaking $floor or later" \
        "shipped 90 or more days ago (ADR 0036)"
  fi
fi
echo "Protocol window $floor...$current${ios_tag:+ (newest iOS release $ios_tag: $ios_current)}"

# The app target's xcconfig (ADR 0011). Exactly one unconditional `PERCOLATOR_SU_PUBLIC_KEY = <key>` line: Xcode lets a
# [config=] line or a later assignment win, so another one would make this check a key Release doesn't embed. As Xcode
# reads it: `//` starts a comment, `$()` is empty (base64 `//` is written `/$()/`).
key_config="$root/apps/mac/Config/Percolator.xcconfig"
key_lines=$(grep -c '^[[:space:]]*PERCOLATOR_SU_PUBLIC_KEY[^A-Za-z0-9_]' "$key_config" || true)
key_line=$(grep '^[[:space:]]*PERCOLATOR_SU_PUBLIC_KEY[[:space:]]*=' "$key_config" || true)
[[ "$key_lines" == 1 && -n "$key_line" ]] ||
  die "apps/mac/Config/Percolator.xcconfig needs exactly one PERCOLATOR_SU_PUBLIC_KEY line, unconditional (found $key_lines)"
public_key=${key_line#*=}
public_key=${public_key%%//*}
public_key=${public_key//\$()/}
public_key=$(echo "$public_key" | tr -d "\"' \t\r")
[[ -n "$public_key" ]] || die "PERCOLATOR_SU_PUBLIC_KEY is empty in apps/mac/Config/Percolator.xcconfig (run Sparkle's generate_keys)"
# The DMG is signed by the identity's SHA-1 hash: a renewed certificate keeps the same name.
identities=$("$SECURITY" find-identity -v -p codesigning)
identity_line=$(grep -m1 -e "\"Developer ID Application: .* ($team)\"" <<< "$identities" || true)
identity=$(sed -n 's/.*"\(Developer ID Application: .*\)".*/\1/p' <<< "$identity_line")
identity_hash=$(sed -n 's/^[[:space:]]*[0-9]*)[[:space:]]*\([0-9A-Fa-f]\{40\}\)[[:space:]].*/\1/p' <<< "$identity_line")
[[ -n "$identity" && -n "$identity_hash" ]] || die "no 'Developer ID Application: … ($team)' identity in the keychain"
"$XCRUN" notarytool history --keychain-profile "$profile" > /dev/null ||
  die "notarytool can't use the keychain profile '$profile' (xcrun notarytool store-credentials $profile)"

# The build number is the commit count on main, of the release commit about to be made.
build=$(($(g rev-list --count HEAD) + 1))

# The live appcast (through the redirect), so a version or build that can't ship is refused before any build.
fetched=$(mktemp -d)
live_appcast="$fetched/appcast.xml"
code=0
http=$("$CURL" -fsSL -o "$live_appcast" -w '%{http_code}' "$feed") || code=$?
if [[ "$http" == 404 ]]; then
  echo "no live appcast at $feed: first release"
elif ((code != 0)); then
  die "fetching $feed failed (curl $code, HTTP $http)"
else
  # Both spellings: the <sparkle:version> element and the older enclosure attribute.
  published() { # published <name>: every value of sparkle:<name> in the live appcast
    grep -o -e "<sparkle:$1>[^<]*</sparkle:$1>" -e "sparkle:$1=\"[^\"]*\"" "$live_appcast" |
      sed -e "s/^<sparkle:$1>//" -e "s/<\/sparkle:$1>$//" -e "s/^sparkle:$1=\"//" -e 's/"$//' || true
  }
  while IFS= read -r existing; do
    [[ "$existing" =~ ^[0-9]+(\.[0-9]+)*$ ]] || continue
    version_gt "$version" "$existing" || die "version $version isn't greater than the live appcast's version $existing"
  done <<< "$(published shortVersionString)"
  while IFS= read -r existing; do
    [[ "$existing" =~ ^[0-9]+$ ]] || continue
    ((build > 10#$existing)) ||
      die "build $build isn't greater than the live appcast's build $existing (release from main, after the last release)"
  done <<< "$(published version)"
fi

# Delta sources (#1145): the zips of the newest $delta_count published Mac releases below this one, kept in a cache
# across releases (only what's missing or changed is downloaded; checked by the asset's SHA-256). generate_appcast
# makes a delta from each. A release without its zip, or a failed download, gives no delta (installs of it take the
# full zip); a release list that can't be read stops here, before the build.
step "Fetching the last $delta_count Mac releases' zips (delta sources)"
listed=$(gh_retry "$GH" api "repos/$repo/releases?per_page=100" --paginate \
  --jq '.[] | select(.draft | not) | select(.tag_name | startswith("mac/")) | "\(.tag_name) \(.id)"') ||
  die "can't list the releases of $repo (gh auth status?)"
earlier=() # "<version> <id>", newest first
while read -r t id; do
  v=${t#mac/}
  [[ "$v" =~ ^[0-9]+(\.[0-9]+)*$ ]] && version_gt "$version" "$v" || continue
  for ((i = 0; i < ${#earlier[@]}; i++)); do version_gt "$v" "${earlier[i]%% *}" && break; done
  earlier=(${earlier[@]+"${earlier[@]:0:i}"} "$v $id" ${earlier[@]+"${earlier[@]:i}"})
done <<< "$listed"
mkdir -p "$archives"
delta_sources=()
for entry in ${earlier[@]+"${earlier[@]:0:delta_count}"}; do
  read -r v id <<< "$entry"
  name="Percolator-$v.zip"
  state= digest=
  read -r _ state digest <<< "$(gh_release_assets "$repo" "$id" | awk -v n="$name" '$1 == n' | head -1)" || true
  if [[ "$state" != uploaded || "$digest" != sha256:* ]]; then
    echo "warning: no delta from $v: mac/$v has no complete $name with a digest" >&2; continue
  fi
  if [[ ! -f "$archives/$name" || "sha256:$(gh_sha256 "$archives/$name")" != "$digest" ]]; then
    rm -rf "$archives/.partial" "$archives/$name"
    mkdir -p "$archives/.partial"
    if ! gh_retry "$GH" release download "mac/$v" --repo "$repo" --pattern "$name" --dir "$archives/.partial" --clobber > /dev/null; then
      echo "warning: no delta from $v: downloading $name failed" >&2; continue
    fi
    if [[ "sha256:$(gh_sha256 "$archives/.partial/$name")" != "$digest" ]]; then
      echo "warning: no delta from $v: the downloaded $name isn't the published one ($digest)" >&2; continue
    fi
    mv "$archives/.partial/$name" "$archives/$name"
    echo "  fetched $name"
  else
    echo "  cached $name"
  fi
  delta_sources+=("$name")
done
rm -rf "$archives/.partial"
for f in "$archives"/*.zip; do # only the current sources stay (each is ~330 MB)
  [[ -f "$f" ]] || continue
  [[ " ${delta_sources[*]-} " == *" $(basename "$f") "* ]] || rm -f "$f"
done

# CI green for HEAD: a CI run on main for this commit whose `test` job passed (a nightly of the same head counts). Else
# dispatch CI on main and wait for it. A dry run only warns.
ci_green() { # ci_green <sha>: 0 green, 1 not, 2 can't tell
  local ids id tested
  ids=$(gh_retry "$GH" run list --repo "$repo" --workflow "$ci_workflow" --branch main --commit "$1" --status completed \
    --json databaseId --jq '.[].databaseId') || return 2
  for id in $ids; do
    tested=$(gh_retry "$GH" run view "$id" --repo "$repo" --json jobs --jq '.jobs[] | select(.name == "test") | .conclusion') ||
      return 2
    [[ "$tested" != success ]] || return 0
  done
  return 1
}
dispatched() { # dispatched <sha>: the ids of manual CI runs for it
  gh_retry "$GH" run list --repo "$repo" --workflow "$ci_workflow" --branch main --commit "$1" --event workflow_dispatch \
    --json databaseId --jq '.[].databaseId'
}
ci=0
ci_green "$base" || ci=$?
if ((ci == 2)); then die "can't read the CI runs of $repo (gh auth status?)"; fi
if ((ci == 0)); then
  echo "CI is green for $(short "$base")"
elif ((dry_run)); then
  echo "warning: CI isn't green for $(short "$base"); a release dispatches it and waits" >&2
else
  step "CI isn't green for $(short "$base"): dispatching $ci_workflow on main and waiting for it"
  before=$(dispatched "$base") || die "can't read the CI runs of $repo"
  gh_retry "$GH" workflow run "$ci_workflow" --repo "$repo" --ref main > /dev/null || die "can't dispatch $ci_workflow"
  run_id=
  for ((poll = 0; poll < ci_polls; poll++)); do
    for id in $(dispatched "$base" || true); do
      grep -q -x "$id" <<< "$before" || { run_id=$id; break; }
    done
    [[ -z "$run_id" ]] || break
    "$gh_sleep" 15
  done
  [[ -n "$run_id" ]] || die "the dispatched $ci_workflow run for $(short "$base") never showed up"
  "$GH" run watch "$run_id" --repo "$repo" --exit-status > /dev/null || true # the outcome is read below
  # A newer run for main (the nightly) cancels it by concurrency: wait for the runs of this commit still going.
  for ((round = 0; round < 3; round++)); do
    ci_green "$base" && break
    going=$(gh_retry "$GH" run list --repo "$repo" --workflow "$ci_workflow" --branch main --commit "$base" \
      --json databaseId,status --jq '.[] | select(.status != "completed") | .databaseId') || break
    [[ -n "$going" ]] || break
    for id in $going; do "$GH" run watch "$id" --repo "$repo" --exit-status > /dev/null || true; done
  done
  ci_green "$base" ||
    die "CI isn't green for $(short "$base"): https://github.com/$repo/actions/runs/$run_id (a private repo skips its tests, #313)"
fi

# 2. Release notes: compiled (unless an earlier run left them for review), nothing for mac left pending, then the
# person's OK before they're frozen in the release commit.
if [[ ! -f "$notes_file" ]]; then
  step "Compiling the release notes"
  "$here/release-notes/compile.sh" mac "$version" > /dev/null ||
    die "can't compile the release notes for mac $version (scripts/release-notes/compile.sh mac $version)"
  compiled_now=1
else
  compiled_now=0 # committed (already frozen) or waiting for review
fi
pending=
all_platforms=$(platforms | tr '\n' ',' | sed 's/,$//')
shopt -s nullglob
for fragment in "$next_dir"/*.txt; do
  hit=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -n "${line//[[:space:]]/}" ]] || continue
    parse_fragment_line "$line" "${fragment#"$root/"}"
    if list_has "${frag_plist:-$all_platforms}" mac; then hit=1; fi # (no break: every line is validated)
  done < "$fragment"
  ((hit == 0)) || pending+="  ${fragment#"$root/"}"$'\n'
done
shopt -u nullglob
[[ -z "$pending" ]] || die "release notes for mac still pending (scripts/release-notes/compile.sh mac $version):"$'\n'"$pending"
public_notes=$("$here/release-notes/read.sh" mac "$version") || die "can't read the release notes for mac $version"
echo
echo "Public release notes ($notes_rel; INTERNAL and (#N) refs are left out):"
if [[ -n "$public_notes" ]]; then sed 's/^/  | /' <<< "$public_notes"; else echo "  (none: INTERNAL only)"; fi
echo
if ((dry_run)); then
  echo "dry run: the notes aren't asked about"
elif ((compiled_now == 0 && notes_waiting == 0)); then
  echo "the notes are committed: frozen already"
elif ((notes_approved)); then
  echo "notes approved (--notes-approved)"
elif [[ -t 0 ]]; then
  answer=
  read -r -p "Edit $notes_rel if needed, then type ok to freeze the notes and release (anything else stops): " answer || true
  if [[ "$answer" != ok ]]; then
    echo "Stopped; the compiled notes stay in $notes_rel for the next run."
    exit 3
  fi
else
  echo "The notes wait for the person's OK in $notes_rel (uncommitted; edits allowed). Then run:"
  echo "  scripts/release.sh mac --version $version --notes-approved"
  echo "To drop them: git checkout -- release-notes && git clean -fd release-notes"
  exit 3
fi
public_notes=$("$here/release-notes/read.sh" mac "$version") || die "can't read the release notes for mac $version"

# 3. Release commit (the version in the xcconfig, the compiled notes) and tag, local only until the build passes.
step "Release commit and tag $tag"
awk -v v="$version" '/^[[:space:]]*MARKETING_VERSION[[:space:]]*=/ { sub(/=.*/, "= " v) } { print }' "$version_config" \
  > "$version_config.release" && mv "$version_config.release" "$version_config"
rollback_armed=1
g add -A -- apps/mac/Config/Project.xcconfig release-notes
g commit -q -m "chore: release Percolator $version for Mac" || die "can't make the release commit"
release_commit=$(g rev-parse HEAD)
g tag -a "$tag" "$release_commit" -m "Percolator $version" || die "can't create the tag $tag"
[[ "$(g rev-list --count HEAD)" == "$build" ]] || die "build number drift: expected $build"

# Work dir
updates="$work/updates"
rm -rf "$work"
mkdir -p "$updates"
printf '%s\n' "${public_notes:-Percolator $version}" > "$work/release-notes.md"
echo "Percolator $version ($build), signed as $identity ($identity_hash)"

# 4. Archive the tagged commit and export (the version comes from the committed xcconfig)
step "Archiving"
"$here/remove-stale-pbxproj.sh" "$root"
"$XCODEBUILD" archive \
  -project "$root/apps/mac/Percolator.xcodeproj" \
  -scheme Percolator \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -archivePath "$work/Percolator.xcarchive" \
  -clonedSourcePackagesDirPath "$release_root/SourcePackages" \
  -skipPackagePluginValidation \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="Developer ID Application" \
  DEVELOPMENT_TEAM="$team" \
  OTHER_CODE_SIGN_FLAGS=--timestamp \
  CURRENT_PROJECT_VERSION="$build"

# Sparkle's tools come with the package the archive resolved; the Keychain's EdDSA key must be the xcconfig's, or
# generate_appcast would sign an update no installed copy accepts.
for tool in generate_appcast generate_keys; do
  [[ -x "$SPARKLE_BIN/$tool" ]] || die "no $tool in $SPARKLE_BIN"
done
keychain_key=$("$SPARKLE_BIN/generate_keys" -p) || die "generate_keys -p can't read the EdDSA key from the login Keychain"
keychain_key=$(tr -d " \t\r\n" <<< "$keychain_key")
[[ "$keychain_key" == "$public_key" ]] ||
  die "the Keychain's EdDSA public key is '$keychain_key', but Percolator.xcconfig's PERCOLATOR_SU_PUBLIC_KEY is $public_key"
cat > "$work/ExportOptions.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>developer-id</string>
  <key>signingStyle</key>
  <string>manual</string>
  <key>teamID</key>
  <string>$team</string>
  <key>signingCertificate</key>
  <string>Developer ID Application</string>
</dict>
</plist>
PLIST
step "Exporting"
"$XCODEBUILD" -exportArchive \
  -archivePath "$work/Percolator.xcarchive" \
  -exportPath "$work/export" \
  -exportOptionsPlist "$work/ExportOptions.plist"
app="$work/export/Percolator.app"
[[ -d "$app" ]] || die "the export made no Percolator.app"

# Verify
step "Verifying the signature"
# The menu bar helper (#110) is an app bundle in Helpers: notarization wants it hardened-runtime signed like the rest.
# The browser host (#322) is one too, with its framework and four helper apps (Contents/Frameworks), each signed with
# its own entitlements (scripts/browser-host/sign.sh, install mode): every one must be hardened and free of
# get-task-allow, and the export's re-signing must have kept exactly what each needs (a helper that lost one crashes).
# Every helper app found there is checked, so a new one (an Alerts helper) can't ship unchecked.
browser_host="$app/Contents/Helpers/Percolator Browser Host.app"
browser_helpers="$browser_host/Contents/Frameworks"
helper_app() { echo "$browser_helpers/Percolator Browser Host Helper$1.app"; }
helpers=("$app/Contents/Helpers/percolatord" "$app/Contents/Helpers/percolator-pty-helper" "$app/Contents/Helpers/percolator-mcp" "$app/Contents/Helpers/percolator-sim-worker" "$app/Contents/Helpers/xcslot" "$app/Contents/Helpers/Percolator Menu.app" "$browser_host" "$browser_helpers/Chromium Embedded Framework.framework")
for suffix in "" " (GPU)" " (Plugin)" " (Renderer)"; do helpers+=("$(helper_app "$suffix")"); done
if [[ -d "$browser_helpers" ]]; then
  while IFS= read -r -d '' found; do
    known=0
    for helper in "${helpers[@]}"; do [[ "$helper" == "$found" ]] && known=1; done
    ((known)) || helpers+=("$found")
  done < <(find "$browser_helpers" -maxdepth 1 -name '*.app' -print0 | LC_ALL=C sort -z)
fi
# Entitlements each must have (+) and must not have (-), as sign.sh's install mode signs them (entitlements/*.plist).
jit=com.apple.security.cs.allow-jit
unsigned_memory=com.apple.security.cs.allow-unsigned-executable-memory
no_library_validation=com.apple.security.cs.disable-library-validation
required_entitlements() { # required_entitlements <helper>: "+key"/"-key" words
  case "$1" in
    "$browser_host") echo "-$no_library_validation" ;;
    "$(helper_app "")") echo "-$no_library_validation" ;;
    "$(helper_app " (GPU)")") echo "+$unsigned_memory -$no_library_validation" ;;
    "$(helper_app " (Plugin)")") echo "+$jit +$unsigned_memory +$no_library_validation" ;;
    # The sandboxed renderer (#343) runs web content: JIT only, nothing that widens what injected code can map.
    "$(helper_app " (Renderer)")") echo "+$jit -$unsigned_memory -$no_library_validation" ;;
  esac
}
"$CODESIGN" --verify --deep --strict --verbose=2 "$app" || die "codesign --verify failed for Percolator.app"
for helper in "${helpers[@]}"; do
  name=$(basename "$helper")
  [[ -e "$helper" ]] || die "$name is missing from the app"
  "$CODESIGN" --verify --deep --strict --verbose=2 "$helper" || die "codesign --verify failed for $name"
  # Captured first: grep -q in a pipe could end codesign with SIGPIPE, which pipefail reports as a failure.
  details=$("$CODESIGN" -d --verbose=2 "$helper" 2>&1) || die "codesign -d failed for $name"
  grep -q 'flags=0x[0-9a-f]*([^)]*runtime' <<< "$details" || die "$name is not signed with the hardened runtime"
  # No entitlements = empty output, exit 0 (fine: nothing below matches).
  entitlements=$("$CODESIGN" -d --entitlements - --xml "$helper" 2> /dev/null) ||
    die "codesign can't read the entitlements of $name"
  entitlements=$(tr -d ' \t\r\n' <<< "$entitlements") # (not ${…//…}: quadratic on a large string)
  [[ "$entitlements" != *'get-task-allow</key><true/>'* ]] || die "$name has the get-task-allow entitlement"
  for rule in $(required_entitlements "$helper"); do
    key=${rule:1}
    if [[ "$rule" == +* ]]; then
      [[ "$entitlements" == *"<key>$key</key><true/>"* ]] || die "$name lacks the $key entitlement"
    else
      [[ "$entitlements" != *"<key>$key</key><true/>"* ]] || die "$name has the $key entitlement"
    fi
  done
done
# #542: a hardened daemon gives a person ticket only to a peer stating get-task-allow false (apps/mac/Release.entitlements;
# LWCR can't match an absent key): an export that dropped it would lock the person out of the shipped app.
for bundle in "$app" "$app/Contents/Helpers/Percolator Menu.app"; do
  name=$(basename "$bundle")
  entitlements=$("$CODESIGN" -d --entitlements - --xml "$bundle" 2> /dev/null) || die "codesign can't read the entitlements of $name"
  entitlements=$(tr -d ' \t\r\n' <<< "$entitlements")
  [[ "$entitlements" == *'<key>com.apple.security.get-task-allow</key><false/>'* ]] ||
    die "$name doesn't state get-task-allow false"
done
info="$app/Contents/Info.plist"
plist_value() { "$PLISTBUDDY" -c "Print :$1" "$info" 2> /dev/null || true; }
[[ $(plist_value SUFeedURL) == "$feed" ]] || die "SUFeedURL is '$(plist_value SUFeedURL)', expected $feed"
[[ $(plist_value SUPublicEDKey) == "$public_key" ]] ||
  die "SUPublicEDKey is '$(plist_value SUPublicEDKey)', expected Percolator.xcconfig's $public_key"
[[ $(plist_value CFBundleShortVersionString) == "$version" ]] ||
  die "CFBundleShortVersionString is '$(plist_value CFBundleShortVersionString)', expected $version"
[[ $(plist_value CFBundleVersion) == "$build" ]] || die "CFBundleVersion is '$(plist_value CFBundleVersion)', expected $build"


# dSYMs (#720): every binary's, checked by UUID and kept in build/dsyms before notarization; uploaded as an asset of
# this release. docs/releasing.md.
step "Keeping the dSYMs"
dsyms_dir=${PERCOLATOR_DSYMS_DIR:-$root/build/dsyms}
PERCOLATOR_DSYMS_DIR=$dsyms_dir "$DSYMS" collect "$work/Percolator.xcarchive" "$app" "$build" ||
  die "the archive's dSYMs can't be kept (scripts/dsyms)"
dsyms_zip="$dsyms_dir/Percolator-$build.dSYMs.zip"
[[ -f "$dsyms_zip" ]] || die "scripts/dsyms kept no $dsyms_zip"

# Notarize, staple, DMG
notarize() { # notarize <file>
  local output status=0 id
  output=$("$XCRUN" notarytool submit "$1" --keychain-profile "$profile" --wait 2>&1) || status=$?
  echo "$output"
  if ((status != 0)) || ! grep -q 'status: Accepted' <<< "$output"; then
    id=$(sed -n 's/^[[:space:]]*id: //p' <<< "$output" | head -1)
    die "notarization of $(basename "$1") failed; see xcrun notarytool log ${id:-<id>} --keychain-profile $profile"
  fi
}
step "Notarizing the app"
"$DITTO" -c -k --keepParent "$app" "$work/notarize.zip"
notarize "$work/notarize.zip"
"$XCRUN" stapler staple "$app"
"$XCRUN" stapler validate "$app"
zip="$updates/Percolator-$version.zip"
"$DITTO" -c -k --keepParent "$app" "$zip"

step "Making the DMG"
dmg="$work/Percolator-$version.dmg"
staging="$work/dmg"
mkdir -p "$staging"
"$DITTO" "$app" "$staging/Percolator.app"
ln -s /Applications "$staging/Applications"
"$HDIUTIL" create -volname Percolator -srcfolder "$staging" -ov -format UDZO "$dmg"
"$CODESIGN" --force --sign "$identity_hash" --timestamp "$dmg"
notarize "$dmg"
"$XCRUN" stapler staple "$dmg"
"$XCRUN" stapler validate "$dmg"

step "Checking Gatekeeper"
"$SPCTL" -a -t exec -vv "$app" || die "Gatekeeper rejects the app"
"$SPCTL" -a -t open --context context:primary-signature -vv "$dmg" || die "Gatekeeper rejects the DMG"


# Appcast: this release's item only, its enclosure at this release's download URL (the redirect serves the latest
# release's appcast.xml, so any older install updates straight to it).
# The earlier releases' zips sit beside this one: generate_appcast makes a delta from each (its delta enclosures at the
# same prefix: the deltas are assets of this release). Only the files the manifest names are uploaded.
step "Making the appcast"
stage() { ln -f "$1" "$2" 2> /dev/null || cp -f "$1" "$2"; } # (a copy across volumes)
for name in ${delta_sources[@]+"${delta_sources[@]}"}; do stage "$archives/$name" "$updates/$name"; done
appcast_args=(--download-url-prefix "https://github.com/$repo/releases/download/$tag/" --maximum-versions 1
  --maximum-deltas "$delta_count")
if [[ -n "$public_notes" ]]; then
  printf '%s\n' "$public_notes" > "$updates/Percolator-$version.md"
  appcast_args+=(--embed-release-notes)
fi
"$SPARKLE_BIN/generate_appcast" "${appcast_args[@]}" "$updates"
[[ -f "$updates/appcast.xml" ]] || die "generate_appcast made no appcast.xml"
deltas=$(cd "$updates" && find . -maxdepth 1 -type f -name '*.delta' | sed 's|^\./||' | LC_ALL=C sort)
echo "Deltas: $(grep -c . <<< "$deltas" || true) (from ${#delta_sources[@]} earlier releases)"

# The assets exactly as verified, with their SHA-256: publishing (now or on a re-run) uploads these, never a rebuild.
assets="$work/assets"
mkdir -p "$assets"
stage "$zip" "$assets/Percolator-$version.zip"
stage "$dmg" "$assets/Percolator-$version.dmg"
stage "$dmg" "$assets/Percolator.dmg"
stage "$updates/appcast.xml" "$assets/appcast.xml"
stage "$dsyms_zip" "$assets/Percolator-$build.dSYMs.zip"
while IFS= read -r name; do [[ -z "$name" ]] || stage "$updates/$name" "$assets/$name"; done <<< "$deltas"
{
  printf '%s\n' "Percolator-$version.zip" "Percolator-$version.dmg" Percolator.dmg appcast.xml "Percolator-$build.dSYMs.zip"
  [[ -z "$deltas" ]] || printf '%s\n' "$deltas"
} | while IFS= read -r name; do
  echo "$(gh_sha256 "$assets/$name") $name"
done > "$work/assets.sha256"
echo "$release_commit" > "$work/built"

if ((dry_run)); then
  echo
  echo "Built and checked Percolator $version ($build) in $work. A release uploads to $tag on $repo:"
  sed 's/^[^ ]* /  /' "$work/assets.sha256"
  exit 0 # (the release commit and tag are dropped on exit)
fi

# 5. Push main and the tag; 6-7. draft, upload, publish
push_release
publish_release
