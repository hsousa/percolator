#!/usr/bin/env bash
# Release the Mac app to GitHub Releases (#207) or the iOS app to TestFlight (#440) from this Mac. One-time setup and
# the flow: docs/releasing.md.
#
# Usage:
#   scripts/release.sh mac|ios [--version <v>]   release the next version (scripts/release-version.sh <app>), or <v>
#                                            (YY.N, or YY.N.P for a patch): preflight gates, notes review, the
#                                            release commit pushed to main (free to move from then on), CI on that
#                                            commit, build and check, then the tag <app>/<v>. mac: sign, notarize, upload to a draft GitHub Release, publish it.
#                                            ios: upload to App Store Connect, What to Test, the external TestFlight
#                                            group, Beta App Review, a GitHub Release never marked latest
#   scripts/release.sh mac|ios --dry-run         every gate and the whole build, then drop the release commit and tag
#   scripts/release.sh mac|ios --notes-approved  the notes a run without a terminal compiled (exit 3) are approved
#   scripts/release.sh mac|ios --ci-waived <why> release though CI isn't green for the release commit (none dispatched), the
#                                            reason recorded in the tag; the person decides, never a default
#   scripts/release.sh mac --no-website          publish without refreshing the website (scripts/website.sh deploy,
#                                            run after every published Mac release; its failure only warns)
#   scripts/release.sh all [--version mac=<v>] [--version ios=<v>]  both apps (#1245): each one with notes pending (or
#                                            waiting, or HEAD its unfinished release; any other is skipped) compiles
#                                            its notes, one stop (exit 3) reviews them all; --notes-approved releases
#                                            the Mac, then iOS, from ONE release commit tagged mac/<v> and ios/<v>.
#                                            The other options pass through. (The Mac run makes that commit with
#                                            --with ios=<v>; an iOS run whose HEAD is it tags and builds it.)
#   scripts/release.sh mac|ios|all --preflight-only  every gate (the CI wait included), then stop: nothing compiled,
#                                            committed or built; a tagged version is left for a re-run to resume
#   scripts/release.sh mac|ios|all --status   read-only: `::state <app> <version> <stage> [detail]` per app, stage
#                                            nothing|pending|notes-waiting|committed|tagged|built|pushed|drafted|released
#   scripts/release.sh mac|ios|all --beta     a beta YY.N-beta.K of the next version (#1274, ADR 0041; docs/releasing.md
#                                            Betas): a prerelease, TestFlight group Beta, notes = every pending line
#   scripts/release.sh mac|ios|all --promote|--no-promote  a final of a version with betas (one of them required):
#                                            ship the newest beta's build (tagged on its commit) or build afresh
# For an agent (/ptr:release, #1273), stdout carries `::phase <id> start|waiting|progress|done|failed [detail]` lines:
# a CI wait announces its run URL and ETA, then a line per minute's poll; a long wait (notarization, App Store Connect)
# a heartbeat every PERCOLATOR_RELEASE_HEARTBEAT seconds (60); a failure `::phase <id> failed exit=<n>`.
# A re-run of a tagged version (HEAD tagged <app>/<v>, or --version <v>) never rebuilds: it pushes and uploads what that
# build verified, sending only what's missing, then publishes. Exit 3 = the notes wait for the person's OK.
#
# Every tool is overridable by env (XCODEBUILD, CODESIGN, XCRUN, DITTO, HDIUTIL, SPCTL, SECURITY, PLISTBUDDY, CURL,
# GIT, GH, ASC, JQ, SPARKLE_BIN, DSYMS = scripts/dsyms, WEBSITE = scripts/website.sh), as are PERCOLATOR_RELEASE_ROOT,
# PERCOLATOR_RELEASE_YEAR, PERCOLATOR_RELEASE_REPO, PERCOLATOR_NOTARY_{PROFILE,KEYCHAIN,USE_ASC_KEY},
# PERCOLATOR_ASC_{PROFILE,KEY_ID,ISSUER_ID,KEY_PATH,APP_ID}, PERCOLATOR_TESTFLIGHT_{GROUP,BETA_GROUP},
# PERCOLATOR_{FEED,BETA_FEED}_URL, PERCOLATOR_RELEASE_NOW (epoch seconds), PERCOLATOR_RELEASE_SLEEP,
# PERCOLATOR_RELEASE_ATTEMPTS, PERCOLATOR_RELEASE_CI_POLLS and
# PERCOLATOR_RELEASE_ASC_POLLS, PERCOLATOR_RELEASE_HEARTBEAT (scripts/tests/test-release.sh runs it against stubs).
set -euo pipefail
export NO_COLOR=1

root=${PERCOLATOR_RELEASE_ROOT:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)}
team=${PERCOLATOR_TEAM:-THP5S299RN}
repo=${PERCOLATOR_RELEASE_REPO:-hsousa/percolator}
# Baked into every build, never changes: a redirect rule sends it to the latest GitHub Release's asset.
feed=${PERCOLATOR_FEED_URL:-https://percolator.updates.butitworks.com/appcast.xml}
# The beta feed (#1274, ADR 0041), baked too: the redirect sends it to the newest mac/* release's, prereleases included.
beta_feed=${PERCOLATOR_BETA_FEED_URL:-https://percolator.updates.butitworks.com/beta/appcast.xml}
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
ASC=${ASC:-asc}
JQ=${JQ:-jq}
# App Store Connect (iOS): the asc CLI's profile for reads and TestFlight steps; the API key's own files for xcodebuild.
asc_profile=${PERCOLATOR_ASC_PROFILE:-percolator}
asc_key_id=${PERCOLATOR_ASC_KEY_ID:-T9A27CZKM9}
asc_issuer=${PERCOLATOR_ASC_ISSUER_ID:-d61f93ca-7007-43de-9376-21d2da4aaa01}
asc_key_path=${PERCOLATOR_ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_$asc_key_id.p8}
asc_app=${PERCOLATOR_ASC_APP_ID:-6833256273}
# Notarization login: an app-specific password in the login keychain file. Always with --keychain: a login saved without
# it can't be read once the screen is locked (#1292). The API key has the Admin role, so it is used only when asked for
# (PERCOLATOR_NOTARY_USE_ASC_KEY=1), never as a silent fallback.
if [[ ${PERCOLATOR_NOTARY_USE_ASC_KEY:-} == 1 ]]; then
  notary_auth=(--key "$asc_key_path" --key-id "$asc_key_id" --issuer "$asc_issuer")
  notary_auth_error="notarytool can't use the App Store Connect API key $asc_key_id ($asc_key_path)"
else
  notary_profile=${PERCOLATOR_NOTARY_PROFILE:-percolator-notary}
  notary_keychain=${PERCOLATOR_NOTARY_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}
  notary_auth=(--keychain-profile "$notary_profile" --keychain "$notary_keychain")
  notary_auth_error="notarytool can't use the login '$notary_profile' in $notary_keychain. If it isn't saved there, run:
  xcrun notarytool store-credentials $notary_profile --apple-id <apple id> --team-id $team --keychain \"$notary_keychain\""
fi
testflight_group=${PERCOLATOR_TESTFLIGHT_GROUP:-Public}
asc_polls=${PERCOLATOR_RELEASE_ASC_POLLS:-20}
SPARKLE_BIN=${SPARKLE_BIN:-$release_root/SourcePackages/artifacts/sparkle/Sparkle/bin}
gh_attempts=${PERCOLATOR_RELEASE_ATTEMPTS:-5}
gh_sleep=${PERCOLATOR_RELEASE_SLEEP:-sleep}

heartbeat_every=${PERCOLATOR_RELEASE_HEARTBEAT:-60}
if [[ ! "$heartbeat_every" =~ ^[0-9]*\.?[0-9]+$ || "$heartbeat_every" =~ ^[0.]+$ ]]; then
  echo "error: PERCOLATOR_RELEASE_HEARTBEAT must be a positive number of seconds (got '$heartbeat_every')" >&2; exit 1
fi

die() { echo "error: $*" >&2; exit 1; }
# Phase markers (#1273) go to fd 3, the script's own stdout, so a captured command's output never swallows them.
exec 3>&1
current_phase=
phase() { echo "::phase $*" >&3; }
step() { current_phase=$1; shift; phase "$current_phase" start; echo "==> $*"; } # step <phase id> <text>
heartbeat() { # heartbeat <phase id> <command...>: runs it; while it runs, a progress line every $heartbeat_every s
  local id=$1 ticker code=0 started=$SECONDS; shift
  (
    trap 'kill "$nap" 2> /dev/null; exit 0' TERM
    while :; do
      sleep "$heartbeat_every" & nap=$!
      wait "$nap"
      kill -0 "$$" 2> /dev/null || exit 0 # (the script was killed: no orphan ticking on)
      phase "$id" progress "elapsed=$((SECONDS - started))s"
    done
  ) > /dev/null 2>&1 &
  ticker=$!
  "$@" || code=$?
  kill "$ticker" 2> /dev/null || true
  wait "$ticker" 2> /dev/null || true
  return "$code"
}
usage() { sed -n '2,45s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; }

script_args=("$@") # (for a restart on a newer main)
platform= version= versions=() dry_run=0 notes_approved=0 website=1 ci_waived= with= preflight_only=0 status_only=0
beta=0 promote=
promoting=0 newest_beta_tag= beta_version= beta_commit= beta_release_id= # (a promotion's: set by the preflight or resume)
while (($#)); do
  case "$1" in
    --version) [[ $# -ge 2 ]] || die "--version needs a value"; version=$2; versions+=("$2"); shift ;;
    --with) [[ $# -ge 2 ]] || die "--with needs <app>=<v>"; with=$2; shift ;;
    --ci-waived)
      [[ $# -ge 2 && -n "${2//[[:space:]]/}" ]] || die "--ci-waived needs a reason (--ci-waived \"<why>\")"
      ci_waived=$2; shift ;;
    --dry-run) dry_run=1 ;;
    --notes-approved) notes_approved=1 ;;
    --no-website) website=0 ;;
    --preflight-only) preflight_only=1 ;;
    --status) status_only=1 ;;
    --beta) beta=1 ;;
    --promote) promote=1 ;;
    --no-promote) promote=0 ;;
    -h | --help) usage; exit 0 ;;
    -*) die "unknown option $1" ;;
    *) [[ -z "$platform" ]] || die "unexpected argument $1 (the version is --version <v>)"; platform=$1 ;;
  esac
  shift
done
# other: the app whose releases bound the protocol floor (ADR 0036).
case "$platform" in
  mac) app_name=Mac other=ios other_name=iOS for_app= ;;
  ios) app_name=iOS other=mac other_name=Mac for_app=" for iOS" ;;
  all) app_name= other= other_name= for_app= ;;
  "") die "which app? scripts/release.sh mac|ios|all [--version <v>]" ;;
  *) die "unknown app '$platform' (mac, ios, all)" ;;
esac
((!preflight_only || !dry_run)) || die "--preflight-only runs the gates alone; --dry-run builds too: pick one"
((!beta)) || [[ -z "$promote" ]] || die "--promote and --no-promote are for a final release, not --beta"
version_config_rel=apps/$platform/Config/Project.xcconfig
other_config_rel=apps/$other/Config/Project.xcconfig
# --with <other>=<v> (from `all`): the release commit also releases the other app at <v>, its notes waiting beside ours.
with_version=
if [[ -n "$with" ]]; then
  [[ "$platform" != all && "${with%%=*}" == "$other" ]] || die "--with takes $other=<v> (the other app)"
  with_version=${with#*=}
fi

# Helpers (version, notes, GitHub) come from this script's own directory; the tags and notes they read are root's.
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
DSYMS=${DSYMS:-$here/dsyms}
WEBSITE=${WEBSITE:-$here/website.sh}
export PERCOLATOR_RELEASE_ROOT=$root GIT
# shellcheck source=release-notes/lib.sh
source "$here/release-notes/lib.sh"
# shellcheck source=github-release.sh
source "$here/github-release.sh"

g() { "$GIT" -C "$root" "$@"; }
short() { g rev-parse --short "$1"; }
# Betas (#1274, ADR 0041): YY.N-beta.K, a prerelease of YY.N; the release of YY.N outranks all of them.
is_stable() { [[ "$1" =~ ^[0-9]+(\.[0-9]+)*$ ]]; }
is_beta() { [[ "$1" =~ ^[0-9]+(\.[0-9]+)*-beta\.[0-9]+$ ]]; }
release_gt() { # release_gt <a> <b>: a > b, each YY.N[.P] or YY.N-beta.K
  local a=${1%%-beta.*} b=${2%%-beta.*} ak= bk=
  [[ "$1" != *-beta.* ]] || ak=${1##*-beta.}
  [[ "$2" != *-beta.* ]] || bk=${2##*-beta.}
  version_gt "$a" "$b" && return 0
  version_gt "$b" "$a" && return 1
  [[ -n "$bk" ]] || return 1 # (b is the release: nothing of its version outranks it)
  [[ -z "$ak" ]] || ((10#$ak > 10#$bk))
}
display_of() { # display_of <version>: "26.3 beta 2" for a beta, the version itself otherwise
  if [[ "$1" == *-beta.* ]]; then echo "${1%%-beta.*} beta ${1##*-beta.}"; else echo "$1"; fi
}
newest_beta() { # newest_beta <platform> <YY.N>: its highest beta tag of that version, nothing when none
  local t k best= bk=0
  while IFS= read -r t; do
    k=${t#"$1/$2-beta."}
    [[ "$k" =~ ^[0-9]+$ ]] && ((10#$k > bk)) && { bk=$((10#$k)); best=$t; }
  done <<< "$(g tag --list "$1/$2-beta.*")"
  echo "$best"
}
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
pending_for() { # pending_for <platform>: the fragments (repo paths, one per line) holding a line for it; validates each
  local fragment line hit all
  all=$(platforms | tr '\n' ',' | sed 's/,$//')
  shopt -s nullglob
  for fragment in "$next_dir"/*.txt; do
    hit=0
    while IFS= read -r line || [[ -n "$line" ]]; do
      [[ -n "${line//[[:space:]]/}" ]] || continue
      parse_fragment_line "$line" "${fragment#"$root/"}"
      if list_has "${frag_plist:-$all}" "$1"; then hit=1; fi # (no break: every line is validated)
    done < "$fragment"
    ((hit == 0)) || echo "${fragment#"$root/"}"
  done
  shopt -u nullglob
}
waiting_version() { # waiting_version <platform> [beta]: the version of its compiled notes (a beta's snapshot with
  # "beta") waiting for review (untracked); with $beta set, a beta's
  local dir=
  [[ "${2:-}" != beta ]] && ((!beta)) || dir=beta/
  g status --porcelain --untracked-files=all -- "release-notes/$1" |
    sed -n "s|^?? release-notes/$1/$dir\([0-9][0-9.]*\(-beta\.[0-9][0-9]*\)\{0,1\}\)\.md\$|\1|p" | head -1
}
landed_version() { # landed_version <platform>: the version HEAD holds a release commit of (its MARKETING_VERSION with that
  # version's notes, or its newest beta's, committed) that has no tag yet: landed on main, CI or the build to go (#1388)
  local v file b best= commit
  v=$(g show "HEAD:apps/$1/Config/Project.xcconfig" 2> /dev/null |
    sed -n 's/^[[:space:]]*MARKETING_VERSION[[:space:]]*=[[:space:]]*\([0-9][0-9.]*\)[[:space:]]*$/\1/p') || return 0
  is_stable "$v" || return 0
  file="release-notes/$1/$v.md"
  if ! g cat-file -e "HEAD:$file" 2> /dev/null; then
    while IFS= read -r b; do
      [[ "$b" == "$v"-beta.* ]] && is_beta "$b" || continue
      if [[ -z "$best" ]] || release_gt "$b" "$best"; then best=$b; fi
    done <<< "$(g ls-tree --name-only HEAD "release-notes/$1/beta/" | sed -n 's|.*/\([^/]*\)\.md$|\1|p')"
    [[ -n "$best" ]] || return 0
    v=$best file="release-notes/$1/beta/$best.md"
  fi
  ! g rev-parse -q --verify "refs/tags/$1/$v" > /dev/null || return 0
  # (a promotion's notes commit: its tag goes on the beta's commit, see promoted_half)
  commit=$(g log -1 --diff-filter=A --format=%H HEAD -- "$file")
  ! g log -1 --format=%b "$commit" | grep -q '^Promoted: ' || return 0
  echo "$v"
}
head_releases() { # head_releases <platform>: HEAD is its release commit (tagged, or landed without its tag yet)
  [[ -n "$(g tag --points-at HEAD --list "$1/*")" || -n "$(landed_version "$1")" ]] || promoted_half "$1"
}
promoted_at_head() { # promoted_at_head <platform>: the version whose notes HEAD, a promotion's notes commit (#1274), adds
  g log -1 --format=%b HEAD | grep -q '^Promoted: ' || return 0
  g diff-tree --no-commit-id --name-only -r --diff-filter=A HEAD -- "release-notes/$1/" |
    sed -n "s|^release-notes/$1/\([0-9][0-9.]*\)\.md\$|\1|p" | head -1
}
promoted_half() { # promoted_half <platform>: HEAD is a promotion's notes commit adding the platform's notes, its tag
  # still missing (`all --promote` stopped after the Mac)
  local v
  v=$(promoted_at_head "$1")
  [[ -n "$v" ]] && ! g rev-parse -q --verify "refs/tags/$1/$v" > /dev/null
}

# all (#1245): each app with something to release runs this script on its own (Mac first). Without --notes-approved
# each compiles its notes and stops (no terminal: exit 3), then ONE review covers them all; approved, the Mac run makes
# the release commit for both (--with ios=<v>) and iOS tags and builds that same commit.
release_all() {
  local entry p v mac_version= ios_version= included=() waiting=() args=() common=() code answer again
  for entry in ${versions[@]+"${versions[@]}"}; do
    case "$entry" in
      mac=* | ios=*) v=${entry#*=}; if ((beta)); then require_beta_version "$v"; else require_version "$v"; fi; if [[ "$entry" == mac=* ]]; then mac_version=$v; else ios_version=$v; fi ;;
      *) die "all takes a version per app: --version mac=<v> --version ios=<v> (got '$entry')" ;;
    esac
    again+=" --version $entry"
  done
  [[ -z "$with" ]] || die "--with is for one app (all passes it)"
  for p in mac ios; do
    # (HEAD a promotion's notes commit: that app's release is that version, its tag on the beta's commit, so resuming
    # it needs the version; the lines added after the beta stay pending for the next one)
    # (likewise a landed release commit without its tag: that version, whatever the next one would be)
    v=$(promoted_at_head "$p")
    [[ -n "$v" ]] || v=$(landed_version "$p")
    if [[ -n "$v" ]]; then
      if [[ "$p" == mac ]]; then mac_version=${mac_version:-$v}; else ios_version=${ios_version:-$v}; fi
    fi
    if [[ -n "$v" || -n "$(pending_for "$p")" || -n "$(waiting_version "$p")" ]] || head_releases "$p"; then included+=("$p"); else
      echo "$p: nothing pending, skipped"
    fi
  done
  ((${#included[@]})) || die "nothing to release: no app has pending or waiting notes, or an unfinished release at HEAD"
  if [[ "$promote" == 1 ]]; then # (one notes commit promotes both; a fresh build of the other needs its own commit)
    for p in "${included[@]}"; do
      if [[ "$p" == mac ]]; then v=$mac_version; else v=$ios_version; fi
      [[ -n "$v" ]] || v=$("$here/release-version.sh" "$p") || die "can't work out the next version"
      g rev-parse -q --verify "refs/tags/$p/$v" > /dev/null || [[ -n "$(newest_beta "$p" "$v")" ]] ||
        die "all --promote: $p has no beta of $v to promote; release the apps one at a time (the one with a beta: scripts/release.sh <app> --promote)"
    done
  fi
  ((dry_run == 0)) || common+=(--dry-run)
  ((preflight_only == 0)) || common+=(--preflight-only)
  [[ -z "$ci_waived" ]] || common+=(--ci-waived "$ci_waived")
  ((!beta)) || common+=(--beta)
  case "$promote" in 1) common+=(--promote) ;; 0) common+=(--no-promote) ;; esac
  [[ -z "$promote" ]] || again+=" --$( ((promote)) || echo no-)promote"
  ((!beta)) || again+=" --beta"
  waiting_rel() { if ((beta)); then echo "release-notes/$1/beta/$(waiting_version "$1").md"; else echo "release-notes/$1/$(waiting_version "$1").md"; fi; }
  version_of() { if [[ "$1" == mac ]]; then echo "$mac_version"; else echo "$ios_version"; fi; }
  run_app() { # run_app <platform> [args...]: this script for one app; sets code
    local p=$1; shift
    args=("$p")
    [[ -z "$(version_of "$p")" ]] || args+=(--version "$(version_of "$p")")
    [[ "$p" != mac ]] || ((website)) || args+=(--no-website)
    echo
    echo "==> $p"
    code=0
    PERCOLATOR_RELEASE_IN_ALL=1 "${BASH_SOURCE[0]}" "${args[@]}" ${common[@]+"${common[@]}"} "$@" || code=$?
  }
  stopped() { # stopped <platform> [option]: a run failed; nothing after it runs
    echo "error: the $1 release stopped (exit $code); fix it, then resume with:" >&2
    echo "  scripts/release.sh all$again${2:+ $2}" >&2
    exit "$code"
  }
  if ((notes_approved == 0 && dry_run == 0)); then
    for p in "${included[@]}"; do
      run_app "$p" < /dev/null
      if ((code == 3)); then waiting+=("$p"); elif ((code != 0)); then stopped "$p"; fi
    done
    ((${#waiting[@]})) || exit 0
    echo
    echo "The notes wait for the person's OK (uncommitted; edits allowed):"
    for p in "${waiting[@]}"; do echo "  $(waiting_rel "$p")"; done
    if [[ -t 0 ]]; then
      answer=
      read -r -p "Edit them if needed, then type ok to freeze them and release (anything else stops): " answer || true
      [[ "$answer" == ok ]] || { echo "Stopped; the compiled notes stay for the next run."; exit 3; }
    else
      for p in "${waiting[@]}"; do phase notes waiting "$(waiting_rel "$p")"; done
      echo "Then run:"
      echo "  scripts/release.sh all$again --notes-approved"
      echo "To drop them: git checkout -- release-notes && git clean -fd release-notes"
      exit 3
    fi
  fi
  ((dry_run)) || common+=(--notes-approved)
  for p in "${included[@]}"; do
    v=
    # The Mac's release commit carries iOS too when both wait (a dry run builds each from its own commit).
    if [[ "$p" == mac && " ${included[*]} " == *" ios "* ]] && ((dry_run == 0)); then v=$(waiting_version ios); fi
    if [[ -n "$v" ]] && [[ -n "$(waiting_version mac)" ]]; then run_app "$p" --with "ios=$v"; else run_app "$p"; fi
    if ((code != 0)); then if ((dry_run)); then stopped "$p" --dry-run; else stopped "$p" --notes-approved; fi; fi
  done
  exit 0
}

# --status (#1273): where each app's release stands, so a re-run of /ptr:release picks up there. Read-only (fetches
# origin's tags): the app's newest tag unless its GitHub Release is published (tagged: no verified build in
# build/release; built; pushed; drafted), else compiled notes waiting for the OK, a combined release commit at HEAD
# its tag still missing (committed), pending fragments (the next version), or nothing left (released, its URL).
release_status() {
  local p t b c v found work_dir verified fragments count stage
  g fetch -q --tags origin main 2> /dev/null || echo "warning: can't fetch origin; reading local tags only" >&2
  for p in mac ios; do
    [[ "$platform" == all || "$platform" == "$p" ]] || continue
    t=$(newest_tag "$p") stage=
    b=$(newest_beta "$p" "$("$here/release-version.sh" "$p")") # (a beta of the next version: an unfinished one, or
    for c in "$t" "$b"; do                                      # the build a final may promote; after the stable one)
      [[ -n "$c" ]] || continue
      t=$c
      v=${t#"$p/"}
      found=$(gh_releases_tagged "$repo" "$t") || die "can't list the releases of $repo (gh auth status?)"
      work_dir="$release_root/$v"
      [[ "$p" == mac ]] || work_dir="$release_root/ios-$v"
      verified=$work_dir/assets.sha256 # (what resume checks before it trusts the build)
      [[ "$p" == mac ]] || verified=$work_dir/PercolatorCompanion.xcarchive/Info.plist
      [[ ! -f "$work_dir/promoted" || "$p" == mac ]] || verified=$work_dir/promoted
      if [[ -z "$found" ]]; then
        if [[ -n "$(g ls-remote --tags origin "refs/tags/$t" 2> /dev/null)" ]]; then stage=pushed
        elif [[ -f "$work_dir/built" && "$(cat "$work_dir/built")" == "$(g rev-parse "$t^{commit}")" &&
          -e "$verified" ]]; then stage=built
        else stage=tagged
        fi
      elif [[ "$found" == *true* ]]; then stage=drafted
      fi
      [[ -z "$stage" ]] || break
    done
    if [[ -n "$stage" ]]; then echo "::state $p $v $stage"; continue; fi
    v=$(waiting_version "$p")
    if [[ -n "$v" ]]; then echo "::state $p $v notes-waiting release-notes/$p/$v.md"; continue; fi
    v=$(waiting_version "$p" beta)
    if [[ -n "$v" ]]; then echo "::state $p $v notes-waiting release-notes/$p/beta/$v.md"; continue; fi
    v=$(landed_version "$p")
    if [[ -n "$v" ]]; then echo "::state $p $v committed"; continue; fi
    if promoted_half "$p"; then echo "::state $p $(promoted_at_head "$p") committed promote"; continue; fi
    fragments=$(pending_for "$p") || exit 1 # (it named the bad fragment)
    count=$(grep -c . <<< "$fragments" || true)
    if ((count > 0)); then
      v=$("$here/release-version.sh" "$p") || die "can't work out the next version"
      echo "::state $p $v pending $count fragment$( ((count == 1)) || echo s)${b:+ beta=${b#"$p/"}}"
    elif [[ -n "$t" ]]; then
      echo "::state $p ${t#"$p/"} released https://github.com/$repo/releases/tag/$t"
    else
      echo "::state $p - nothing"
    fi
  done
  exit 0
}
((!status_only)) || release_status
[[ "$platform" != all ]] || release_all

# Exit: a release commit not yet on main is dropped (the compiled notes stay in the tree for the next run); once landed
# only an unpushed tag is.
release_commit= base= landed=0 rollback_armed=0 fetched= key_dir=
rollback() {
  g tag -d "$tag" > /dev/null 2>&1 || true
  # (Stopped right after main took the commit: the push updated origin/main, so what landed is never undone.)
  if ((!dry_run)) && [[ -n "$release_commit" ]] && on_main "$release_commit"; then landed=1; fi
  # (No release commit yet = the commit itself failed: its staged changes are undone the same way.)
  if ((!landed)) && [[ -z "$release_commit" || "$(g rev-parse HEAD)" == "$release_commit" ]]; then
    g reset -q "$base"
    g checkout -q "$base" -- "$version_config_rel"
    if [[ -n "$with_version" ]]; then g checkout -q "$base" -- "$other_config_rel"; fi
  fi
  rm -f "$work/built"
  if ((landed)); then
    if ((dry_run)); then echo "dry run: dropped $tag"; else
      echo "The release commit $(short "$release_commit") is on main, without its tag $tag: re-run scripts/release.sh" \
        "$platform --version $version to release it, or land the fix, update HEAD to main and run the same" >&2
    fi
    return
  fi
  if ((dry_run)); then
    echo "dry run: dropped the release commit and $tag"
    if ((${compiled_now:-0})); then echo "The notes it compiled wait in release-notes/ for review (or: git checkout -- release-notes && git clean -fd release-notes)"; fi
    return
  fi
  echo "Dropped the release commit and $tag (nothing was pushed). Compiled notes stay in release-notes/: re-run to" \
    "release, or discard them with: git checkout -- release-notes && git clean -fd release-notes" >&2
}
on_exit() {
  local code=$?
  if ((code != 0 && code != 3)); then phase "${current_phase:-preflight}" failed "exit=$code"; fi
  if ((rollback_armed)); then rollback; fi
  if [[ -n "$fetched" ]]; then rm -rf "$fetched"; fi
  if [[ -n "$key_dir" ]]; then rm -rf "$key_dir"; fi
}
trap on_exit EXIT
trap 'exit 130' INT TERM HUP

# restart_on_new_main: main moved before this release reached it: start again there, the notes keeping their OK (notes
# that landed meanwhile are pending, which stops the run).
restart_on_new_main() {
  local tries=${PERCOLATOR_RELEASE_TRY:-1}
  ((tries < 5)) || die "origin/main moved $tries times before the release could land; run it again when it is quieter"
  echo "origin/main moved: starting again from it"
  if ((rollback_armed)); then rollback 2> /dev/null; rollback_armed=0; fi
  if [[ -n "$fetched" ]]; then rm -rf "$fetched"; fi
  if ((!notes_approved && (${compiled_now:-0} || ${notes_waiting:-0}) && ${notes_ok:-0})); then script_args+=(--notes-approved); fi
  PERCOLATOR_RELEASE_TRY=$((tries + 1)) exec "$here/release.sh" "${script_args[@]}"
}
on_main() { g merge-base --is-ancestor "$1" origin/main; } # on_main <commit>
# land_release: the release commit goes to main before CI and the build (#1388, ADR 0068), so main may move while they
# run. Rejected because main moved = made again on the new main.
land_release() {
  step land "Pushing the release commit $(short "$release_commit") to main"
  if ! g push -q origin "$release_commit:refs/heads/main"; then
    g fetch -q origin main || die "can't push the release commit to main, nor fetch it"
    if ! on_main "$release_commit"; then # (on it: it landed, the error came after)
      [[ "$(g rev-parse origin/main)" == "$base" ]] || restart_on_new_main
      die "can't push the release commit to main"
    fi
  fi
  landed=1
}
# push_release: push the tag (a promotion: its notes commit too, together). A failed push keeps the tag and its build: a
# re-run pushes.
push_release() {
  step push "Pushing $tag"
  local refs=("refs/tags/$tag")
  ((!promoting)) || refs+=("$release_commit:refs/heads/main")
  if g push -q --atomic origin "${refs[@]}"; then rollback_armed=0; return; fi
  g fetch -q origin main || true
  if on_main "$release_commit" && [[ -n "$(g ls-remote --tags origin "refs/tags/$tag" 2> /dev/null)" ]]; then
    rollback_armed=0; return # it was pushed; the error came after
  fi
  if ((!promoting)) || on_main "$release_commit" || [[ "$(g rev-parse origin/main)" == "$base" ]]; then
    rollback_armed=0
    die "pushing failed; $tag stays local: re-run scripts/release.sh $platform --version $version to push and publish"
  fi
  die "origin/main moved since the preflight ($(short "$base") -> $(short origin/main)); release again from the new main"
}

# publish_release: a draft GitHub Release of the tag holding every built asset (checked by digest), then published as
# latest. Re-runs send only what's missing.
publish_release() {
  local found id draft count latest
  step draft "Drafting the GitHub Release $tag on $repo"
  found=$(gh_releases_tagged "$repo" "$tag") || die "can't list the releases of $repo (gh auth status?)"
  if [[ -z "$found" ]]; then
    # Never retried blindly: a create that failed after GitHub made it would leave two drafts.
    # A beta is a prerelease (#1274): never latest, so the feed, Percolator.dmg and /releases/latest stay stable.
    "$GH" release create "$tag" --repo "$repo" --draft --verify-tag --title "Percolator $display" \
      $( ((!beta)) || echo --prerelease) --notes-file "$work/release-notes.md" > /dev/null ||
      echo "warning: creating the draft failed; checking whether it exists" >&2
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
  step upload "Uploading the assets"
  gh_upload_assets "$repo" "$tag" "$id" "$work/assets" "$work/assets.sha256" || die "the upload isn't complete; re-run to send what's missing"
  if [[ "$draft" == true ]]; then
    step publish "Publishing $tag"
    gh_retry "$GH" api -X PATCH "repos/$repo/releases/$id" -F draft=false -f make_latest="$( ((beta)) && echo false || echo true)" \
      > /dev/null || die "publishing $tag failed; re-run to retry"
  fi
  if ((beta)); then
    latest=$(gh_retry "$GH" api "repos/$repo/releases/latest" --jq .tag_name 2> /dev/null) || latest=
    [[ "$latest" != "$tag" ]] || die "the beta $tag is the latest release of $repo: make the last stable one latest (gh release edit <tag> --latest)"
    echo
    echo "Published Percolator $display (prerelease):"
    echo "  release   https://github.com/$repo/releases/tag/$tag"
    echo "  appcast   $beta_feed (opted-in installs)"
    echo "Skipped the website (a beta)"
    phase website skipped
    phase release done "https://github.com/$repo/releases/tag/$tag"
    return
  fi
  latest=$(gh_retry "$GH" api "repos/$repo/releases/latest" --jq .tag_name) || die "can't read the latest release of $repo"
  [[ "$latest" == "$tag" ]] || die "published, but the latest release of $repo is '$latest', not $tag (gh release edit $tag --latest)"
  echo
  echo "Published Percolator $version:"
  echo "  release   https://github.com/$repo/releases/tag/$tag"
  echo "  appcast   $feed"
  echo "  download  ${feed%/*}/Percolator.dmg"
  refresh_website
  phase release done "https://github.com/$repo/releases/tag/$tag"
}

# refresh_website (#1181): the site's release notes page and download caption read the compiled Mac notes at build
# time, so a published Mac release redeploys it from the release commit. A failure warns: the release is out already.
refresh_website() {
  if ((!website)); then
    echo "Skipped the website (--no-website); refresh it with: scripts/website.sh deploy"
    phase website skipped
    return
  fi
  step website "Refreshing the website"
  if "$WEBSITE" deploy; then phase website done; else
    echo "warning: the release is published, but the website didn't refresh; run scripts/website.sh deploy" >&2
    phase website failed warning
  fi
}

# iOS (#440). asc_: the asc CLI on the release profile. asc_auth: xcodebuild's automatic signing and upload with the API
# key (cloud-managed distribution certificate).
asc_() {
  # The .p8, not the stored profile: the keychain can refuse an agent's shell (#1447). PERCOLATOR_ASC_PROFILE picks one.
  if [[ -n ${PERCOLATOR_ASC_PROFILE:-} || ! -f "$asc_key_path" ]]; then "$ASC" --profile "$asc_profile" "$@"; return; fi
  env -u ASC_PROFILE ASC_BYPASS_KEYCHAIN=0 ASC_KEY_ID="$asc_key_id" ASC_ISSUER_ID="$asc_issuer" \
    ASC_PRIVATE_KEY_PATH="$asc_key_path" "$ASC" "$@"
}
asc_auth=(-allowProvisioningUpdates -authenticationKeyPath "$asc_key_path" -authenticationKeyID "$asc_key_id"
  -authenticationKeyIssuerID "$asc_issuer")
export_options() { # export_options <export|upload>: ExportOptions.plist for App Store Connect
  cat << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>app-store-connect</string>
  <key>destination</key>
  <string>$1</string>
  <key>signingStyle</key>
  <string>automatic</string>
  <key>teamID</key>
  <string>$team</string>
  <key>manageAppVersionAndBuildNumber</key>
  <false/>
  <key>uploadSymbols</key>
  <true/>
</dict>
</plist>
PLIST
}
# check_ios_archive: the archive holds this release's version and build.
check_ios_archive() {
  local info="$archive/Info.plist" value
  [[ -f "$info" ]] || die "no archive at $archive"
  value=$("$PLISTBUDDY" -c 'Print :ApplicationProperties:CFBundleShortVersionString' "$info" 2> /dev/null || true)
  [[ "$value" == "$marketing" ]] || die "the archive's CFBundleShortVersionString is '$value', expected $marketing"
  value=$("$PLISTBUDDY" -c 'Print :ApplicationProperties:CFBundleVersion' "$info" 2> /dev/null || true)
  [[ "$value" == "$build" ]] || die "the archive's CFBundleVersion is '$value', expected $build"
}
# build_ios: archive the tagged commit, export it for App Store Connect to a file (signing checked before the push).
build_ios() {
  step archive "Archiving the iOS app"
  "$here/remove-stale-pbxproj.sh" "$root"
  "$XCODEBUILD" archive \
    -project "$root/apps/ios/PercolatorCompanion.xcodeproj" \
    -scheme PercolatorCompanion \
    -configuration Release \
    -destination generic/platform=iOS \
    -archivePath "$archive" \
    -clonedSourcePackagesDirPath "$release_root/SourcePackages-ios" \
    -skipPackagePluginValidation \
    -skipMacroValidation \
    -disableAutomaticPackageResolution \
    "${asc_auth[@]}" \
    DEVELOPMENT_TEAM="$team" \
    CURRENT_PROJECT_VERSION="$build" || die "the iOS archive failed"
  check_ios_archive
  export_options export > "$work/ExportOptions.plist"
  export_options upload > "$work/UploadOptions.plist"
  step export "Exporting for App Store Connect"
  "$XCODEBUILD" -exportArchive \
    -archivePath "$archive" \
    -exportPath "$work/export" \
    -exportOptionsPlist "$work/ExportOptions.plist" \
    "${asc_auth[@]}" || die "the iOS export failed (is key $asc_key_id an Admin key? cloud signing needs it: docs/releasing.md)"
  compgen -G "$work/export/*.ipa" > /dev/null || die "the export made no .ipa"
  archive_digest > "$work/archive.sha256"
}
archive_digest() { # the archive's files and contents, one digest: a re-run uploads only the archive the build checked
  # Xcode records each upload in the archive's own Info.plist (Distributions): the digest leaves that record out, or a
  # re-run after a successful upload would refuse the very archive it uploaded (#1191).
  local plist
  plist=$(mktemp) || return 1
  cp "$archive/Info.plist" "$plist" 2> /dev/null && { plutil -remove Distributions "$plist" 2> /dev/null || true; }
  {
    (cd "$archive" && find . -type f ! -path ./Info.plist -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256)
    [[ ! -s "$plist" ]] || echo "$(plutil -convert xml1 -o - "$plist" | shasum -a 256 | cut -d' ' -f1)  ./Info.plist"
  } | shasum -a 256 | cut -d' ' -f1
  rm -f "$plist"
}
what_to_test() { # the public notes as TestFlight shows them: plain text, section names for headings, <= 4000 characters
  local text
  text=$(sed -e 's/^## NEW$/New/' -e 's/^## FIXED$/Fixed/' -e 's/^## NEW SINCE BETA \([0-9]*\)$/New since beta \1/' \
    -e 's/^## //' <<< "${public_notes:-Percolator $display}")
  if ((${#text} > 4000)); then text="${text:0:3997}…"; fi
  printf '%s' "$text"
}
# publish_ios: upload (retried; App Store Connect already having the build counts as done), wait for processing, What
# to Test, the external group, Beta App Review, then a GitHub Release not marked latest. Each step checks first, so a
# re-run resumes where one stopped.
publish_ios() {
  local output try build_id existing notes in_group found
  step testflight.upload "Uploading build $build to App Store Connect"
  for ((try = 1; ; try++)); do
    if ((promoting)); then echo "Build $build is on TestFlight already ($newest_beta_tag's)"; break; fi
    if output=$(heartbeat testflight.upload "$XCODEBUILD" -exportArchive -archivePath "$archive" \
      -exportPath "$work/upload" -exportOptionsPlist "$work/UploadOptions.plist" "${asc_auth[@]}" 2>&1); then
      break
    fi
    # The newer wording names the version it has: only this build's counts.
    if grep -q -e 'Redundant Binary Upload' -e 'already uploaded a build' <<< "$output" ||
      grep -q -E "previously uploaded version: [^0-9]*${build}([^0-9]|\$)" <<< "$output"; then
      echo "App Store Connect already has build $build"
      break
    fi
    tail -20 <<< "$output" >&2
    ((try < gh_attempts)) || die "uploading build $build failed; re-run scripts/release.sh ios to retry"
    "$gh_sleep" $((1 << try))
  done
  step testflight.processing "Waiting for App Store Connect to process build $build"
  for ((try = 1; ; try++)); do
    build_id=$(asc_ builds info --app "$asc_app" --build-number "$build" --platform IOS --output json 2> /dev/null |
      "$JQ" -r '.data.id // empty') || true
    [[ -z "$build_id" ]] || break
    ((try < asc_polls)) || die "build $build never showed up in App Store Connect; re-run scripts/release.sh ios to retry"
    phase testflight.processing progress "build $build not listed yet ($try/$asc_polls)"
    "$gh_sleep" 30
  done
  heartbeat testflight.processing asc_ builds wait --app "$asc_app" --build-number "$build" --platform IOS --fail-on-invalid --timeout 60m \
    --output json > /dev/null || die "App Store Connect's processing of build $build failed or timed out; re-run to retry"
  step testflight.notes "What to Test"
  notes=$(what_to_test)
  existing=$(asc_ builds test-notes list --build-id "$build_id" --output json |
    "$JQ" -r '.data[] | select(.attributes.locale == "en-US") | .id') || die "can't read build $build's What to Test"
  if [[ -n "$existing" ]]; then
    asc_ builds test-notes update --build-id "$build_id" --locale en-US --whats-new "$notes" > /dev/null
  else
    asc_ builds test-notes create --build-id "$build_id" --locale en-US --whats-new "$notes" > /dev/null
  fi || die "can't set build $build's What to Test; re-run to retry"
  step testflight.review "TestFlight group $testflight_group and Beta App Review"
  # asc answers this one in its own shape ({"groups": [{"name": …}]}), not JSON:API's data/attributes.
  in_group=$(asc_ builds groups list --build-id "$build_id" --output json |
    "$JQ" -e --arg g "$testflight_group" '[.groups[] | select(.name == $g)] | length') ||
    die "can't read build $build's TestFlight groups"
  if ((in_group == 0)); then
    asc_ builds add-groups --build-id "$build_id" --group "$testflight_group" > /dev/null ||
      die "can't add build $build to the TestFlight group $testflight_group; re-run to retry"
  fi
  # Submitted already (a re-run) = a submission listed; none = not found. Anything else stops: submitting twice fails.
  # stderr apart: asc can answer "none" with exit 0 and a notice there, which isn't JSON (#1447).
  local view submitted= errors="$work/review-view.err"
  if view=$(asc_ builds beta-app-review-submission view --build-id "$build_id" --output json 2> "$errors"); then
    submitted=$("$JQ" -r '.data.id // empty' <<< "$view") || die "can't read build $build's Beta App Review submission"
  elif ! grep -q -i -e 'not found' -e 'no beta app review submission found' -e '404' "$errors"; then
    cat "$errors" >&2
    die "can't read build $build's Beta App Review submission; re-run scripts/release.sh ios to retry"
  fi
  if [[ -z "$submitted" ]]; then
    asc_ testflight review submit --build-id "$build_id" --confirm > /dev/null ||
      die "submitting build $build for Beta App Review failed; re-run scripts/release.sh ios to retry"
  fi
  step github "GitHub Release $tag (not latest: the Mac's feed follows latest)"
  found=$(gh_releases_tagged "$repo" "$tag") || die "can't list the releases of $repo (gh auth status?)"
  if [[ -z "$found" ]]; then
    "$GH" release create "$tag" --repo "$repo" --verify-tag --latest=false --title "Percolator $display for iOS" \
      $( ((!beta)) || echo --prerelease) --notes-file "$work/release-notes.md" > /dev/null ||
      die "creating the GitHub Release $tag failed; re-run to retry"
  fi
  echo
  echo "Released Percolator $display ($build) for iOS: in TestFlight group $testflight_group, waiting for Beta App Review"
  echo "  release   https://github.com/$repo/releases/tag/$tag"
  phase release done "https://github.com/$repo/releases/tag/$tag"
}

stage() { ln -f "$1" "$2" 2> /dev/null || cp -f "$1" "$2"; } # (a copy across volumes)
# Appcast: this release's item only, its enclosure at this release's download URL (the redirect serves the latest
# release's appcast.xml, so any older install updates straight to it).
# The earlier releases' zips sit beside this one: generate_appcast makes a delta from each (its delta enclosures at the
# same prefix: the deltas are assets of this release). Only the files the manifest names are uploaded.
make_appcast() { # make_appcast: $updates/appcast.xml (+ deltas) for $updates/Percolator-$version.zip
  step appcast "Making the appcast"
  for name in ${delta_sources[@]+"${delta_sources[@]}"}; do stage "$archives/$name" "$updates/$name"; done
  appcast_args=(--download-url-prefix "https://github.com/$repo/releases/download/$tag/" --maximum-versions 1
    --maximum-deltas "$delta_count")
  if [[ -n "$public_notes" ]]; then
    printf '%s\n' "$public_notes" > "$updates/Percolator-$version.md"
    appcast_args+=(--embed-release-notes)
  fi
  # The EdDSA key goes to generate_appcast as a file: the Keychain item trusts generate_keys (it made it), so exporting
  # asks nothing, while generate_appcast's own Keychain read prompts for the login password and an unattended release
  # hangs there. A folder only this user can read, removed right after (and on any exit, on_exit).
  key_dir=$(mktemp -d "${TMPDIR:-/tmp}/percolator-release-key.XXXXXX") || die "can't make a folder for the EdDSA key"
  chmod 700 "$key_dir"
  "$SPARKLE_BIN/generate_keys" -x "$key_dir/ed25519" > /dev/null ||
    die "generate_keys can't export the EdDSA key from the login Keychain"
  appcast_args+=(--ed-key-file "$key_dir/ed25519")
  "$SPARKLE_BIN/generate_appcast" "${appcast_args[@]}" "$updates" || die "generate_appcast failed"
  rm -rf "$key_dir"; key_dir=
  [[ -f "$updates/appcast.xml" ]] || die "generate_appcast made no appcast.xml"
  # A beta's item says so where Sparkle shows the version (ADR 0041: the build itself says $marketing, so it can be
  # promoted). The feed isn't signed (no SURequireSignedFeed), so the edit needs no new signature.
  if ((beta)); then
    short="<sparkle:shortVersionString>$marketing</sparkle:shortVersionString>"
    [[ "$(grep -c -F "$short" "$updates/appcast.xml")" == 1 ]] || die "the appcast has no single $short to label as $display"
    sed -i '' "s|$short|<sparkle:shortVersionString>$display</sparkle:shortVersionString>|" "$updates/appcast.xml"
  fi
  deltas=$(cd "$updates" && find . -maxdepth 1 -type f -name '*.delta' | sed 's|^\./||' | LC_ALL=C sort)
  echo "Deltas: $(grep -c . <<< "$deltas" || true) (from ${#delta_sources[@]} earlier releases)"
}

check_sparkle_key() { # Sparkle's tools are there, and the Keychain's EdDSA key is the xcconfig's
  local tool keychain_key
  for tool in generate_appcast generate_keys; do
    [[ -x "$SPARKLE_BIN/$tool" ]] || die "no $tool in $SPARKLE_BIN"
  done
  keychain_key=$("$SPARKLE_BIN/generate_keys" -p) || die "generate_keys -p can't read the EdDSA key from the login Keychain"
  keychain_key=$(tr -d " \t\r\n" <<< "$keychain_key")
  [[ "$keychain_key" == "$public_key" ]] ||
    die "the Keychain's EdDSA public key is '$keychain_key', but Percolator.xcconfig's PERCOLATOR_SU_PUBLIC_KEY is $public_key"
}
# promote_mac (#1274): the beta's verified zip and DMG (its local build, else downloaded from its prerelease and
# checked against GitHub's digest) become this release's; a stable appcast item from the same zip, deltas from the
# earlier releases; the dSYMs stay on the beta's release (scripts/dsyms fetch finds them there).
promote_mac() {
  local src="$release_root/$beta_version" name from state digest
  step promote "Taking $newest_beta_tag's build" # (Sparkle's tools and key: checked in the preflight)
  mkdir -p "$work/beta"
  for name in "Percolator-$beta_version.zip" "Percolator-$beta_version.dmg"; do
    from="$src/assets/$name"
    if [[ -f "$src/built" && "$(cat "$src/built")" == "$beta_commit" && -f "$from" ]] &&
      grep -q -x -F "$(gh_sha256 "$from") $name" "$src/assets.sha256" 2> /dev/null; then
      stage "$from" "$work/beta/$name"
      echo "  $name: the verified local build"
      continue
    fi
    state= digest=
    read -r _ state digest <<< "$(gh_release_assets "$repo" "$beta_release_id" | awk -v n="$name" '$1 == n' | head -1)" || true
    [[ "$state" == uploaded && "$digest" == sha256:* ]] || die "$newest_beta_tag has no complete $name with a digest"
    gh_retry "$GH" release download "$newest_beta_tag" --repo "$repo" --pattern "$name" --dir "$work/beta" --clobber > /dev/null ||
      die "downloading $name from $newest_beta_tag failed; re-run to retry"
    [[ "sha256:$(gh_sha256 "$work/beta/$name")" == "$digest" ]] || die "the downloaded $name isn't $newest_beta_tag's ($digest)"
    echo "  $name: downloaded from $newest_beta_tag"
  done
  zip="$updates/Percolator-$version.zip"
  dmg="$work/Percolator-$version.dmg"
  stage "$work/beta/Percolator-$beta_version.zip" "$zip"
  stage "$work/beta/Percolator-$beta_version.dmg" "$dmg"
  make_appcast
  assets="$work/assets"
  mkdir -p "$assets"
  stage "$zip" "$assets/Percolator-$version.zip"
  stage "$dmg" "$assets/Percolator-$version.dmg"
  stage "$dmg" "$assets/Percolator.dmg"
  stage "$updates/appcast.xml" "$assets/appcast.xml"
  while IFS= read -r name; do [[ -z "$name" ]] || stage "$updates/$name" "$assets/$name"; done <<< "$deltas"
  {
    printf '%s\n' "Percolator-$version.zip" "Percolator-$version.dmg" Percolator.dmg appcast.xml
    [[ -z "$deltas" ]] || printf '%s\n' "$deltas"
  } | while IFS= read -r name; do
    echo "$(gh_sha256 "$assets/$name") $name"
  done > "$work/assets.sha256"
}

# resume: the tag exists. Push and publish what its build verified; never rebuild.
resume() {
  local found sha name
  current_phase=resume
  phase resume start
  release_commit=$(g rev-parse "$tag^{commit}")
  base=$(g rev-parse "$release_commit^")
  local built_commit=$release_commit
  if [[ -f "$work/promoted" ]]; then # (a promotion: the tag is on the beta's commit, main gets the notes commit)
    promoting=1
    read -r release_commit newest_beta_tag < "$work/promoted"
    base=$(g rev-parse "$release_commit^")
  fi
  command -v "$GH" > /dev/null || die "$GH not found"
  found=$(gh_releases_tagged "$repo" "$tag") || die "can't list the releases of $repo (gh auth status?)"
  if [[ -n "$found" && "$found" != *true* && "$(grep -c . <<< "$found")" == 1 ]]; then
    if [[ "$platform" == ios ]]; then echo "Percolator $display for iOS is already released: https://github.com/$repo/releases/tag/$tag"; else
      echo "Percolator $display is already published: https://github.com/$repo/releases/tag/$tag"
    fi
    phase release done "https://github.com/$repo/releases/tag/$tag"
    exit 0
  fi
  local verified=$work/assets.sha256
  [[ "$platform" == mac ]] || verified=$archive/Info.plist
  [[ "$platform" == mac ]] || ((!promoting)) || verified=$work/promoted
  [[ -f "$work/built" && "$(cat "$work/built")" == "$built_commit" && -e "$verified" ]] ||
    die "the tag $tag exists, but $work holds no verified build of it, and publishing never rebuilds. If it isn't" \
      "pushed, drop it (git tag -d $tag, and git reset --hard $tag^ when HEAD is its release commit) and release again"
  if [[ "$platform" == ios ]]; then
    for tool in "$ASC" "$JQ" "$XCODEBUILD" "$PLISTBUDDY"; do command -v "$tool" > /dev/null || die "$tool not found"; done
    [[ -f "$asc_key_path" ]] || die "no App Store Connect API key at $asc_key_path (docs/releasing.md iOS)"
    build=$(g rev-list --count "$built_commit")
    if ((!promoting)); then
      check_ios_archive
      [[ -f "$work/archive.sha256" && "$(archive_digest)" == "$(cat "$work/archive.sha256")" ]] ||
        die "$archive isn't the archive the build verified; release a new version"
    fi
    public_notes=$("$here/release-notes/read.sh" ios "$version") || die "can't read the release notes for ios $version"
  else
    while read -r sha name; do
      [[ -n "$name" ]] || continue
      [[ -f "$work/assets/$name" && "$(gh_sha256 "$work/assets/$name")" == "$sha" ]] ||
        die "$work/assets/$name isn't the file the build verified; release a new version"
    done < "$work/assets.sha256"
  fi
  echo "Resuming Percolator $display$for_app: built and verified at $(short "$built_commit")"
  if [[ -z "$(g ls-remote --tags origin "refs/tags/$tag" 2> /dev/null)" ]]; then
    g fetch -q origin main || die "can't fetch origin main"
    if on_main "$release_commit"; then landed=1
    elif ((!promoting)) || [[ "$(g rev-parse origin/main)" != "$base" ]]; then
      rollback_armed=1 # the unpushed tag can never land; HEAD is reset only when it is the release commit
      die "the release commit of $tag isn't on origin/main, which moved on; release again from the new main"
    fi
    rollback_armed=1
    push_release
  fi
  if [[ "$platform" == ios ]]; then publish_ios; else publish_release; fi
  exit 0
}

# Which version: a tagged HEAD resumes its release (the highest version tagged there); else the next one, counting
# origin's tags too.
g fetch -q --tags origin main || die "can't fetch origin main"
if [[ -n "$version" ]] && is_beta "$version"; then beta=1; fi # (--version 26.3-beta.2 is a beta)
((!beta)) || [[ -z "$promote" ]] || die "--promote and --no-promote are for a final release, not a beta ($version)"
if [[ -z "$version" ]]; then
  at_head=
  while IFS= read -r t; do
    v=${t#"$platform/"}
    # (no kind given: a beta tagged at HEAD resumes too; a promotion's HEAD is never its beta's release)
    if ((beta)); then is_beta "$v" || continue
    elif [[ -z "$promote" ]]; then is_stable "$v" || is_beta "$v" || continue
    else is_stable "$v" || continue
    fi
    if [[ -z "$at_head" ]] || release_gt "$v" "${at_head#"$platform/"}"; then at_head=$t; fi
  done <<< "$(g tag --points-at HEAD --list "$platform/*")"
  v=$(landed_version "$platform")
  if [[ -n "$at_head" ]]; then
    version=${at_head#"$platform/"}
    if is_beta "$version"; then beta=1; fi
  elif [[ "$promote" != 1 && -n "$v" ]] && { ((!beta)) || is_beta "$v"; } && { [[ -z "$promote" ]] || is_stable "$v"; }; then
    version=$v # (its release commit landed, its tag is still to come)
    if is_beta "$version"; then beta=1; fi
  else
    version=$("$here/release-version.sh" "$platform" $( ((!beta)) || echo --beta)) || die "can't work out the next version"
  fi
fi
if ((beta)); then require_beta_version "$version"; else require_version "$version"; fi
marketing=${version%%-beta.*} # what the build says (CFBundleShortVersionString): a beta's is its YY.N
display=$(display_of "$version")
if ((beta)); then
  testflight_group=${PERCOLATOR_TESTFLIGHT_BETA_GROUP:-Beta}
  notes_rel="release-notes/$platform/beta/$version.md"
else
  notes_rel="release-notes/$platform/$version.md"
fi
notes_file="$root/$notes_rel"
tag="$platform/$version"
work="$release_root/$version"
[[ "$platform" == mac ]] || work="$release_root/ios-$version" # (the apps' versions overlap)
archive="$work/PercolatorCompanion.xcarchive"
echo "Releasing Percolator $display$for_app"
if g rev-parse -q --verify "refs/tags/$tag" > /dev/null; then
  ((dry_run == 0)) || die "the tag $tag already exists"
  if ((preflight_only)); then # (the gates ran before it was tagged; a re-run without --preflight-only resumes)
    echo "$tag is tagged already: no preflight; resume with scripts/release.sh $platform --version $version"
    phase preflight done tagged
    exit 0
  fi
  resume
fi

# 1. Preflight
current_phase=preflight
phase preflight start
if [[ "$platform" == mac ]]; then
  tools=("$XCODEBUILD" "$XCRUN" "$CODESIGN" "$DITTO" "$HDIUTIL" "$SPCTL" "$SECURITY" "$PLISTBUDDY" "$CURL" "$GIT" "$GH")
else
  tools=("$XCODEBUILD" "$PLISTBUDDY" "$GIT" "$GH" "$ASC" "$JQ")
fi
for tool in "${tools[@]}"; do
  command -v "$tool" > /dev/null || die "$tool not found"
done
# Clean, except the notes earlier runs compiled and left for review (exit 3): only release-notes/, this version's file
# and the other app's waiting file among them (`all` compiles both before one review).
# What compile.sh leaves: this version's new notes file, and existing fragments rewritten or deleted. Nothing else.
tree=$(g status --porcelain --untracked-files=all)
notes_waiting=0
if [[ -n "$tree" ]]; then
  other_notes_re="^\?\? release-notes/$other/(beta/)?[0-9][0-9.]*(-beta\.[0-9]+)?\.md\$"
  unexpected=$(grep -v -x -F "?? $notes_rel" <<< "$tree" | grep -v -E "$other_notes_re" |
    grep -v -E '^ [MD] release-notes/next/[^/]+\.txt$' || true)
  if [[ -z "$unexpected" ]] && grep -q -x -F "?? $notes_rel" <<< "$tree"; then notes_waiting=1
  elif [[ -z "$unexpected" ]] && grep -q -E "$other_notes_re" <<< "$tree"; then :
  else
    die "the git tree isn't clean; commit or stash first:"$'\n'"$tree"
  fi
fi
with_notes_rel=
if [[ -n "$with_version" ]]; then
  if ((beta)); then require_beta_version "$with_version"; with_notes_rel="release-notes/$other/beta/$with_version.md"; else
    require_version "$with_version"; with_notes_rel="release-notes/$other/$with_version.md"
  fi
  grep -q -x -F "?? $with_notes_rel" <<< "$tree" || die "--with $with: $with_notes_rel isn't waiting for review"
fi
# Landed (#1388): this version's release commit is on main without its tag (an earlier run stopped after landing it, or
# the other app's run made it for both, #1245). HEAD, that commit or a newer one of main with the fix, is what's released.
if [[ "$promote" != 1 && "$(landed_version "$platform")" == "$version" ]]; then landed=1; fi
# (A promoted final's notes may be committed already: `all` commits both apps' in the Mac's notes commit.)
((notes_approved == 0 || notes_waiting || landed)) || { [[ "$promote" == 1 ]] && g cat-file -e "HEAD:$notes_rel" 2> /dev/null; } ||
  die "--notes-approved only approves notes an earlier run compiled and left for review ($notes_rel isn't waiting)"
base=$(g rev-parse HEAD)
if ((landed)); then
  on_main HEAD || { landed=0; die "HEAD ($(short HEAD)) isn't on origin/main ($(short origin/main)): release from main"; }
  release_commit=$base base=$(g rev-parse "$base^")
  echo "$tag's release commit is on main: releasing HEAD, $(short "$release_commit")"
elif [[ "$base" != "$(g rev-parse origin/main)" ]]; then
  on_main HEAD || die "HEAD ($(short HEAD)) isn't origin/main ($(short origin/main)): release from main, level with origin"
  g merge -q --ff-only origin/main ||
    die "can't bring HEAD up to origin/main beside the waiting notes; drop them and compile again:" \
      "git checkout -- release-notes && git clean -fd release-notes"
  notes_ok=$notes_approved
  restart_on_new_main
fi
while IFS= read -r released; do
  [[ -n "$released" ]] || continue
  v=${released#"$platform/"}
  is_stable "$v" || is_beta "$v" || continue
  release_gt "$version" "$v" || die "version $version isn't greater than the released $released"
done <<< "$(g tag --list "$platform/*")"
# A final of a version with betas (#1274): ship the newest beta's build (--promote) or build afresh (--no-promote);
# the person decides (/ptr:release asks), never a default.
newest_beta_tag=
if ((!beta)); then
  newest_beta_tag=$(newest_beta "$platform" "$version")
  if [[ -n "$newest_beta_tag" && -z "$promote" ]]; then
    die "$version has betas (newest $newest_beta_tag): --promote ships its build, --no-promote builds afresh"
  fi
  [[ "$promote" != 1 || -n "$newest_beta_tag" ]] || die "--promote: $version has no beta to promote"
fi
# Promotion (#1274, ADR 0041): the final is the newest beta's build. Its tag goes on the beta's commit; its gates are
# that commit's (the window is checked again: time passed); CI and the build were checked when the beta was made.
promoting=0 src_rev=HEAD beta_version= beta_commit= beta_release_id=
if [[ "$promote" == 1 ]]; then
  promoting=1
  beta_version=${newest_beta_tag#"$platform/"} beta_commit=$(g rev-parse "$newest_beta_tag^{commit}") src_rev=$beta_commit
  found=$(gh_releases_tagged "$repo" "$newest_beta_tag") || die "can't list the releases of $repo (gh auth status?)"
  [[ -n "$found" && "$found" != *true* && "$(grep -c . <<< "$found")" == 1 ]] ||
    die "--promote: $newest_beta_tag isn't a published release; finish it first (scripts/release.sh $platform --version $beta_version)"
  beta_release_id=${found%% *}
  g show "$beta_commit:$version_config_rel" | grep -q -E "^[[:space:]]*MARKETING_VERSION[[:space:]]*=[[:space:]]*${version//./\\.}[[:space:]]*\$" ||
    die "--promote: $newest_beta_tag's commit doesn't build $version"
  echo "Promoting $newest_beta_tag ($(short "$beta_commit")): its build ships as $version"
fi

# The version the release commit writes: exactly one unconditional MARKETING_VERSION line in the app's project xcconfig.
version_config="$root/$version_config_rel"
[[ "$(grep -c '^[[:space:]]*MARKETING_VERSION[^A-Za-z0-9_]' "$version_config" || true)" == 1 ]] &&
  grep -q '^[[:space:]]*MARKETING_VERSION[[:space:]]*=' "$version_config" ||
  die "$version_config_rel needs exactly one MARKETING_VERSION line, unconditional"

# Protocol window (ADR 0036): a frozen floor, no higher than the other app's newest release's current; raised only to a
# version a release of the other app shipped at least 90 days ago (TestFlight builds expire after 90 days). Only stable
# tags count, a beta's included (ADR 0041): betas reach only their testers.
current=$(protocol_value "$src_rev" current)
floor=$(protocol_value "$src_rev" minimumPeer)
[[ "$current" =~ ^[0-9]+$ ]] || die "can't read ProtocolVersion.current from $proto"
[[ "$floor" =~ ^[0-9]+$ ]] ||
  die "ProtocolVersion.minimumPeer is '$floor', not a frozen number: the first public release freezes the floor" \
    "(ADR 0036): set it to $current, keep ProtocolFloorGoldens' set for $current, commit, then release"
((floor <= current)) || die "ProtocolVersion.minimumPeer $floor is above current $current"
other_tag=$(newest_tag "$other")
if [[ -n "$other_tag" ]]; then
  other_current=$(protocol_value "$other_tag" current)
  [[ "$other_current" =~ ^[0-9]+$ ]] || die "can't read ProtocolVersion.current at $other_tag"
  ((floor <= other_current)) ||
    die "minimumPeer $floor is above $other_tag's protocol $other_current: that $other_name app couldn't connect (ADR 0036)"
fi
previous=$(newest_tag "$platform")
if [[ -n "$previous" ]]; then
  previous_floor=$(protocol_value "$previous" minimumPeer)
  # `= current`, or no minimumPeer at all (before the window: exact match), is that release's current.
  [[ -n "$previous_floor" && "$previous_floor" != current ]] || previous_floor=$(protocol_value "$previous" current)
  if [[ "$previous_floor" =~ ^[0-9]+$ ]] && ((floor > previous_floor)); then
    shipped=
    while read -r t date; do
      [[ -n "$t" ]] || continue
      is_stable "${t#"$other/"}" || continue # (#1274: a beta never reached the other app's stable users)
      v=$(protocol_value "$t" current)
      [[ "$v" =~ ^[0-9]+$ ]] || continue
      if ((v >= floor && date <= now - 90 * 86400)); then shipped=$t; fi
    done <<< "$(g for-each-ref --format='%(refname:short) %(creatordate:unix)' "refs/tags/$other/*")"
    [[ -n "$shipped" ]] ||
      die "minimumPeer rises from $previous_floor ($previous) to $floor, but no $other_name release speaking $floor or" \
        "later shipped 90 or more days ago (ADR 0036)"
  fi
fi
echo "Protocol window $floor...$current${other_tag:+ (newest $other_name release $other_tag: $other_current)}"
# CI runs after the landing, on the release commit (ci_gate): here only whether its runs can be read.
((promoting)) || gh_retry "$GH" run list --repo "$repo" --workflow "$ci_workflow" --limit 1 --json databaseId > /dev/null ||
  die "can't read the CI runs of $repo (gh auth status?)"
# TestFlight builds expire after 90 days: a Mac release reminds the person when the newest iOS release nears that.
if [[ "$platform" == mac && -n "$other_tag" ]]; then
  age=$(((now - $(g for-each-ref --format='%(creatordate:unix)' "refs/tags/$other_tag")) / 86400))
  if ((age >= 90)); then
    echo "warning: the newest iOS release $other_tag is $age days old: its TestFlight build has expired (scripts/release.sh ios)" >&2
  elif ((age >= 75)); then
    echo "warning: the newest iOS release $other_tag is $age days old: its TestFlight build expires in $((90 - age)) days" \
      "(scripts/release.sh ios)" >&2
  fi
fi

if [[ "$platform" == mac ]]; then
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
  if ((promoting)); then # (no archive resolves Sparkle's tools: the pinned package, fetched when this checkout lacks it)
    if [[ ! -x "$SPARKLE_BIN/generate_appcast" || ! -x "$SPARKLE_BIN/generate_keys" ]]; then
      "$here/remove-stale-pbxproj.sh" "$root"
      "$XCODEBUILD" -resolvePackageDependencies -project "$root/apps/mac/Percolator.xcodeproj" -scheme Percolator \
        -clonedSourcePackagesDirPath "$release_root/SourcePackages" -disableAutomaticPackageResolution > /dev/null ||
        die "can't resolve the Mac app's packages (Sparkle's tools)"
    fi
    check_sparkle_key
  fi
  # The DMG is signed by the identity's SHA-1 hash: a renewed certificate keeps the same name.
  identities=$("$SECURITY" find-identity -v -p codesigning)
  identity_line=$(grep -m1 -e "\"Developer ID Application: .* ($team)\"" <<< "$identities" || true)
  identity=$(sed -n 's/.*"\(Developer ID Application: .*\)".*/\1/p' <<< "$identity_line")
  identity_hash=$(sed -n 's/^[[:space:]]*[0-9]*)[[:space:]]*\([0-9A-Fa-f]\{40\}\)[[:space:]].*/\1/p' <<< "$identity_line")
  [[ -n "$identity" && -n "$identity_hash" ]] || die "no 'Developer ID Application: … ($team)' identity in the keychain"
  "$XCRUN" notarytool history "${notary_auth[@]}" > /dev/null ||
    die "$notary_auth_error"
  # The signing key must be usable too (a locked keychain fails here, not mid-release): sign a throwaway binary.
  probe="$(mktemp -d)/probe"
  cp /usr/bin/true "$probe"
  "$CODESIGN" --force --sign "$identity_hash" --timestamp "$probe" > /dev/null 2>&1 ||
    die "can't sign with the Developer ID identity (is the login keychain locked? security unlock-keychain)"
  rm -rf "$(dirname "$probe")"
fi

# The build number is the commit count on main, of the release commit (landed, or about to be made).
build=$(($(g rev-list --count "$base") + 1))
((!landed)) || build=$(g rev-list --count "$release_commit")
((!promoting)) || build=$(g rev-list --count "$beta_commit") # (the beta's build ships)

if [[ "$platform" == mac ]]; then
  # The live appcast (through the redirect), so a version or build that can't ship is refused before any build; a beta
  # checks the beta feed's build too (its items say "26.3 beta 1": only the stable feed's versions compare).
  fetched=$(mktemp -d)
  check_feed() { # check_feed <url> <file name>
    local live_appcast="$fetched/$2" code=0 http existing
    http=$("$CURL" -fsSL -o "$live_appcast" -w '%{http_code}' "$1") || code=$?
    if [[ "$http" == 404 ]]; then
      echo "no live appcast at $1: first release"
      return 0
    fi
    ((code == 0)) || die "fetching $1 failed (curl $code, HTTP $http)"
    # Both spellings: the <sparkle:version> element and the older enclosure attribute.
    published() { # published <name>: every value of sparkle:<name> in the live appcast
      grep -o -e "<sparkle:$1>[^<]*</sparkle:$1>" -e "sparkle:$1=\"[^\"]*\"" "$live_appcast" |
        sed -e "s/^<sparkle:$1>//" -e "s/<\/sparkle:$1>$//" -e "s/^sparkle:$1=\"//" -e 's/"$//' || true
    }
    while IFS= read -r existing; do
      [[ "$existing" =~ ^[0-9]+(\.[0-9]+)*$ ]] || continue
      version_gt "$marketing" "$existing" || die "version $marketing isn't greater than the live appcast's version $existing"
    done <<< "$(published shortVersionString)"
    while IFS= read -r existing; do
      [[ "$existing" =~ ^[0-9]+$ ]] || continue
      ((build > 10#$existing)) ||
        die "build $build isn't greater than the live appcast's build $existing (release from main, after the last release)"
    done <<< "$(published version)"
  }
  check_feed "$feed" appcast.xml
  ((!beta)) || check_feed "$beta_feed" beta-appcast.xml
else
  # TestFlight: the API key xcodebuild signs and uploads with, the build number above every build App Store Connect has
  # (Xcode Cloud's included), the external group, and what Beta App Review needs (a dry run only warns about those).
  [[ -f "$asc_key_path" ]] || die "no App Store Connect API key at $asc_key_path (docs/releasing.md iOS)"
  builds_json=$(asc_ builds list --app "$asc_app" --paginate --output json) ||
    die "asc can't list the builds of app $asc_app (key $asc_key_id, or PERCOLATOR_ASC_PROFILE; docs/releasing.md iOS)"
  testflight_build=$("$JQ" -r '[.data[].attributes.version | tonumber? // empty] | max // 0' <<< "$builds_json") ||
    die "can't read the builds of app $asc_app"
  if ((promoting)); then
    "$JQ" -e --arg b "$build" 'any(.data[]; .attributes.version == $b)' <<< "$builds_json" > /dev/null ||
      die "--promote: TestFlight has no build $build ($newest_beta_tag)"
  else
    ((build > testflight_build)) ||
      die "build $build isn't greater than TestFlight's build $testflight_build (release from main, after the last release)"
  fi
  groups_json=$(asc_ testflight groups list --app "$asc_app" --output json) || die "asc can't list the TestFlight groups"
  "$JQ" -e --arg g "$testflight_group" 'any(.data[]; .attributes.name == $g and .attributes.isInternalGroup != true)' \
    <<< "$groups_json" > /dev/null ||
    die "no external TestFlight group '$testflight_group' for app $asc_app (docs/releasing.md iOS)"
  review_json=$(asc_ testflight review view --app "$asc_app" --output json) || die "asc can't read the Beta App Review details"
  missing=$("$JQ" -r '.data[0].attributes as $a | ["contactFirstName", "contactLastName", "contactEmail", "contactPhone"][]
    | select(($a[.] // "") == "")' <<< "$review_json" | tr '\n' ' ') || die "can't read the Beta App Review details"
  info_json=$(asc_ testflight app-localizations list --app "$asc_app" --output json) ||
    die "asc can't read the TestFlight Test Information"
  described=$("$JQ" '[.data[] | select((.attributes.description // "") != "" and (.attributes.feedbackEmail // "") != "")]
    | length' <<< "$info_json") || die "can't read the TestFlight Test Information"
  problems=
  [[ -z "$missing" ]] || problems+="Beta App Review contact details unset: ${missing% }"$'\n'
  ((described > 0)) || problems+="TestFlight Test Information unset: a beta app description and feedback email"$'\n'
  if [[ -n "$problems" ]]; then
    problems="${problems%$'\n'} (App Store Connect > TestFlight; Beta App Review refuses the build without them)"
    if ((dry_run)); then echo "warning: $problems" >&2; else die "$problems"; fi
  fi
  echo "TestFlight: newest build $testflight_build, group $testflight_group"
fi

# Delta sources (#1145): the zips of the newest $delta_count published Mac releases below this one, kept in a cache
# across releases (only what's missing or changed is downloaded; checked by the asset's SHA-256). generate_appcast
# makes a delta from each. A release without its zip, or a failed download, gives no delta (installs of it take the
# full zip); a release list that can't be read stops here, before the build.
delta_sources=()
if [[ "$platform" == mac ]]; then # an iOS release never touches them (its version isn't the Mac's)
  step deltas "Fetching the last $delta_count Mac releases' zips (delta sources)"
  listed=$(gh_retry "$GH" api "repos/$repo/releases?per_page=100" --paginate \
    --jq '.[] | select(.draft | not) | select(.tag_name | startswith("mac/")) | "\(.tag_name) \(.id)"') ||
    die "can't list the releases of $repo (gh auth status?)"
  earlier=() # "<version> <id>", newest first
  while read -r t id; do
    v=${t#mac/}
    { is_stable "$v" || is_beta "$v"; } && release_gt "$version" "$v" || continue # (betas too, #1274)
    [[ "$v" != "$beta_version" ]] || continue # (a promoted beta is this very build)
    for ((i = 0; i < ${#earlier[@]}; i++)); do release_gt "$v" "${earlier[i]%% *}" && break; done
    earlier=(${earlier[@]+"${earlier[@]:0:i}"} "$v $id" ${earlier[@]+"${earlier[@]:i}"})
  done <<< "$listed"
  # The newest stable release is always a source (every non-beta Mac runs it), then the newest others.
  chosen=() stable_entry=
  for entry in ${earlier[@]+"${earlier[@]}"}; do is_stable "${entry%% *}" && { stable_entry=$entry; break; }; done
  [[ -z "$stable_entry" ]] || chosen+=("$stable_entry")
  for entry in ${earlier[@]+"${earlier[@]}"}; do
    ((${#chosen[@]} < delta_count)) || break
    [[ "$entry" == "$stable_entry" ]] || chosen+=("$entry")
  done
  mkdir -p "$archives"
  delta_sources=()
  for entry in ${chosen[@]+"${chosen[@]}"}; do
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
fi

if ((preflight_only)); then
  echo "Preflight passed for Percolator $version$for_app; release with scripts/release.sh $platform --version $version"
  phase preflight done
  exit 0
fi

# 2. Release notes: compiled (unless an earlier run left them for review), nothing for the app left pending, then the
# person's OK before they're frozen in the release commit.
# A beta snapshots every pending line, consuming none (#1274: the final compiles them).
if [[ ! -f "$notes_file" ]]; then
  if ((beta)); then
    step notes "Writing the beta's release notes"
    "$here/release-notes/beta.sh" "$platform" "$version" > /dev/null ||
      die "can't write the release notes for $platform $version (scripts/release-notes/beta.sh $platform $version)"
  else
    step notes "Compiling the release notes"
    "$here/release-notes/compile.sh" "$platform" "$version" ${beta_commit:+--at "$beta_commit"} > /dev/null ||
      die "can't compile the release notes for $platform $version (scripts/release-notes/compile.sh $platform $version)"
  fi
  compiled_now=1
else
  compiled_now=0 # committed (already frozen) or waiting for review
fi
if ((!beta && !promoting)); then # (a promotion leaves the lines added after its beta pending)
  pending=$(pending_for "$platform" | sed 's/^/  /')
  [[ -z "$pending" ]] || die "release notes for $platform still pending (scripts/release-notes/compile.sh $platform $version):"$'\n'"$pending"$'\n'
fi
# The Mac's appcast and GitHub Release carry the year's earlier releases' notes too (#1235: Sparkle shows only
# the newest item's); iOS (TestFlight, per build) and a beta (its notes are every pending line) only this release's.
notes_reader=read.sh
[[ "$platform" != mac ]] || ((beta)) || notes_reader=history.sh
public_notes=$("$here/release-notes/$notes_reader" "$platform" "$version") || die "can't read the release notes for $platform $version"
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
elif [[ -n "${PERCOLATOR_RELEASE_IN_ALL:-}" ]]; then
  exit 3 # `all` asks about every app's notes at once
else
  echo "The notes wait for the person's OK in $notes_rel (uncommitted; edits allowed). Then run:"
  echo "  scripts/release.sh $platform --version $version --notes-approved"
  echo "To drop them: git checkout -- release-notes && git clean -fd release-notes"
  phase notes waiting "$notes_rel"
  exit 3
fi
notes_ok=1 # (approved, or frozen)
public_notes=$("$here/release-notes/$notes_reader" "$platform" "$version") || die "can't read the release notes for $platform $version"

# CI for the release commit: a run of that commit whose `test` job passed (a nightly of the same head counts; never a
# pull request's, which tests a merge). Else dispatch CI and wait for it, on a branch of its own at the commit: main may
# have moved on, and a nightly there would cancel a run on main by concurrency.
ci_ref="release-ci/$platform-$version"
ci_green() { # ci_green <sha>: 0 green, 1 not, 2 can't tell
  local ids id tested
  ids=$(gh_retry "$GH" run list --repo "$repo" --workflow "$ci_workflow" --commit "$1" --status completed \
    --json databaseId,event --jq '.[] | select(.event != "pull_request") | .databaseId') || return 2
  for id in $ids; do
    tested=$(gh_retry "$GH" run view "$id" --repo "$repo" --json jobs --jq '.jobs[] | select(.name == "test") | .conclusion') ||
      return 2
    [[ "$tested" != success ]] || return 0
  done
  return 1
}
dispatched() { # dispatched <sha>: the ids of manual CI runs for it
  gh_retry "$GH" run list --repo "$repo" --workflow "$ci_workflow" --commit "$1" --event workflow_dispatch \
    --json databaseId --jq '.[].databaseId'
}
ci_eta() { # ci_eta: the median minutes of the recent successful CI runs on main that tested (over 5 minutes: a run
  # skipping everything, a private repo's or an unchanged nightly's, concludes success in seconds), nothing when none
  gh_retry "$GH" run list --repo "$repo" --workflow "$ci_workflow" --branch main --status success --limit 10 \
    --json createdAt,updatedAt --jq '[.[] | (.updatedAt | fromdate) - (.createdAt | fromdate) | select(. >= 300)] | sort
      | if length == 0 then empty else (.[length / 2 | floor] / 60 | ceil) end' 2> /dev/null || true
}
wait_run() { # wait_run <id>: until the CI run completes, a progress line per minute's poll (#1273: never a silent watch)
  local view state finished total
  while :; do
    view=$(gh_retry "$GH" run view "$1" --repo "$repo" --json status,jobs \
      --jq '"\(.status) \([.jobs[] | select(.status == "completed")] | length) \(.jobs | length)"') || {
      echo "warning: can't read CI run $1; its outcome decides" >&2
      return 0
    }
    read -r state finished total <<< "$view"
    [[ "$state" != completed ]] || return 0
    echo "CI run $1: $finished/$total jobs done, $((total - finished)) pending ($state)"
    phase ci progress "jobs=$finished/$total"
    "$gh_sleep" 60
  done
}
going_runs() { # going_runs <sha>: the ids of its CI runs not completed yet
  gh_retry "$GH" run list --repo "$repo" --workflow "$ci_workflow" --commit "$1" \
    --json databaseId,event,status --jq '.[] | select(.status != "completed" and .event != "pull_request") | .databaseId'
}
# join_ci: wait for the runs of $release_commit already going (#1388: a killed release leaves its run behind, and a new
# dispatch would cancel it by concurrency). 0: green; 1: none left, dispatch one (a cancelled run or one that skipped its tests
# says nothing about the commit). A failed run ends the release.
join_ci() {
  local going id url outcome
  going=$(going_runs "$release_commit") || die "can't read the CI runs of $repo"
  [[ -n "$going" ]] || return 1
  for id in $going; do
    url="https://github.com/$repo/actions/runs/$id"
    step ci "CI is already running for $(short "$release_commit"): waiting for it"
    echo "CI run: $url"
    phase ci waiting "$url"
    wait_run "$id"
    # (The run's own conclusion first: `test` always runs, so it fails in a cancelled run.)
    outcome=$(gh_retry "$GH" run view "$id" --repo "$repo" --json conclusion,jobs \
      --jq 'if .conclusion == "cancelled" then "cancelled" else ([.jobs[] | select(.name == "test") | .conclusion][0] // "skipped") end') ||
      die "can't read CI run $url"
    case "$outcome" in
      success) return 0 ;;
      cancelled | skipped) echo "CI run $id ended $outcome" ;;
      *) die "CI isn't green for $(short "$release_commit"): $url" ;;
    esac
  done
  return 1
}
ci_waiver=
ci_gate() { # ci_gate: returns once CI is green for the release commit (or waived)
  local ci=0 before run_id poll id eta round going
  current_phase=ci
  ci_green "$release_commit" || ci=$?
  if ((ci == 2)); then die "can't read the CI runs of $repo (gh auth status?)"; fi
  if ((ci == 0)); then :
  elif [[ -n "$ci_waived" ]]; then
    echo "warning: CI isn't green for $(short "$release_commit"): waived ($ci_waived)" >&2
    ci_waiver="CI waived: $ci_waived"
    phase ci done waived
  elif ! join_ci; then
    dispatch_ci
  fi
  if [[ -z "$ci_waiver" ]]; then
    echo "CI is green for $(short "$release_commit")"
    phase ci done green
  fi
  # (left behind by this run or a killed one)
  if [[ -n "$(g ls-remote --heads origin "refs/heads/$ci_ref" 2> /dev/null)" ]]; then
    g push -q origin --delete "refs/heads/$ci_ref" || echo "warning: can't delete the branch $ci_ref on origin" >&2
  fi
}
dispatch_ci() { # dispatch_ci: dispatch CI on the release commit and wait until it is green
  step ci "CI isn't green for $(short "$release_commit"): dispatching $ci_workflow and waiting for it"
  before=$(dispatched "$release_commit") || die "can't read the CI runs of $repo"
  g push -q --force origin "$release_commit:refs/heads/$ci_ref" || die "can't push the branch $ci_ref for CI"
  gh_retry "$GH" workflow run "$ci_workflow" --repo "$repo" --ref "$ci_ref" > /dev/null || die "can't dispatch $ci_workflow"
  run_id=
  for ((poll = 0; poll < ci_polls; poll++)); do
    for id in $(dispatched "$release_commit" || true); do
      grep -q -x "$id" <<< "$before" || { run_id=$id; break; }
    done
    [[ -z "$run_id" ]] || break
    "$gh_sleep" 15
  done
  [[ -n "$run_id" ]] || die "the dispatched $ci_workflow run for $(short "$release_commit") never showed up"
  eta=$(ci_eta)
  echo "CI run: https://github.com/$repo/actions/runs/$run_id (recent runs took ${eta:-?} min)"
  phase ci waiting "https://github.com/$repo/actions/runs/$run_id" "eta=${eta:-?}m"
  wait_run "$run_id"
  # Cancelled for another run of this commit: wait for those still going.
  for ((round = 0; round < 3; round++)); do
    ci_green "$release_commit" && break
    going=$(going_runs "$release_commit") || break
    [[ -n "$going" ]] || break
    for id in $going; do
      echo "CI run $id for $(short "$release_commit") is still going: https://github.com/$repo/actions/runs/$id"
      phase ci waiting "https://github.com/$repo/actions/runs/$id"
      wait_run "$id"
    done
  done
  ci_green "$release_commit" ||
    die "CI isn't green for $(short "$release_commit"): https://github.com/$repo/actions/runs/$run_id (a private repo skips its tests, #313)"
}

# 3. Release commit (the version in the xcconfig, the compiled notes), landed on main at once; then CI on it, the tag (local
# until the build passes).
# --with: the other app's version and notes too (one commit, a tag per app). Landed: the commit exists.
set_version() { # set_version <xcconfig> <version>
  awk -v v="$2" '/^[[:space:]]*MARKETING_VERSION[[:space:]]*=/ { sub(/=.*/, "= " v) } { print }' "$1" > "$1.release" &&
    mv "$1.release" "$1"
}
if ((promoting)); then
  # The notes (and the consumed fragments) in a commit on main; the tag on the beta's commit, the build it ships.
  step commit "Release notes commit; tag $tag on $newest_beta_tag's commit $(short "$beta_commit")"
  rollback_armed=1
  if [[ -n "$(g status --porcelain --untracked-files=all -- release-notes)" ]]; then
    committed=("$notes_rel")
    if [[ -d "$next_dir" || -n "$(g ls-files -- release-notes/next)" ]]; then committed+=(release-notes/next); fi
    subject="chore: release Percolator $version for $app_name"
    if [[ -n "$with_version" ]]; then
      committed+=("$with_notes_rel")
      if [[ "$with_version" == "$version" ]]; then subject+=" and $other_name"; else subject+=" and $with_version for $other_name"; fi
    fi
    g add -A -- "${committed[@]}"
    g commit -q -m "$subject" -m "Promoted: $newest_beta_tag's build" || die "can't make the release notes commit"
  fi
  release_commit=$(g rev-parse HEAD)
elif ((landed)); then
  step commit "The release commit is $(short "$release_commit"), on main already"
  rollback_armed=1
else
  step commit "Release commit and tag $tag"
  set_version "$version_config" "$marketing"
  rollback_armed=1
  subject="chore: release Percolator $display for $app_name"
  committed=("$version_config_rel" "$notes_rel")
  # (The consumed fragments: a pathspec matching nothing, on disk or in the index, fails the add. A beta consumes none.)
  if ((!beta)) && [[ -d "$next_dir" || -n "$(g ls-files -- release-notes/next)" ]]; then committed+=(release-notes/next); fi
  if [[ -n "$with_version" ]]; then
    other_config="$root/$other_config_rel"
    [[ "$(grep -c '^[[:space:]]*MARKETING_VERSION[[:space:]]*=' "$other_config" || true)" == 1 ]] ||
      die "$other_config_rel needs exactly one MARKETING_VERSION line, unconditional"
    set_version "$other_config" "${with_version%%-beta.*}"
    committed+=("$other_config_rel" "$with_notes_rel")
    if [[ "$with_version" == "$version" ]]; then subject+=" and $other_name"; else
      subject+=" and $(display_of "$with_version") for $other_name"
    fi
  fi
  g add -A -- "${committed[@]}"
  g commit -q -m "$subject" || die "can't make the release commit"
  release_commit=$(g rev-parse HEAD)
fi
if ((promoting)); then
  g tag -a "$tag" "$beta_commit" -m "Percolator $display ($newest_beta_tag's build)" || die "can't create the tag $tag"
else
  [[ "$(g rev-list --count HEAD)" == "$build" ]] || die "build number drift: expected $build"
  if ((dry_run)); then echo "dry run: CI runs on the release commit, once it is on main"; else
    ((landed)) || land_release
    ci_gate
  fi
  g tag -a "$tag" "$release_commit" -m "Percolator $display" ${ci_waiver:+-m "$ci_waiver"} || die "can't create the tag $tag"
fi

# Work dir
updates="$work/updates"
rm -rf "$work"
mkdir -p "$updates"
printf '%s\n' "${public_notes:-Percolator $display}" > "$work/release-notes.md"
if ((promoting)); then
  echo "$beta_commit" > "$work/built"
  echo "$release_commit $newest_beta_tag" > "$work/promoted" # (what a resume pushes to main: the notes commit)
  [[ "$platform" != mac ]] || promote_mac
  if ((dry_run)); then
    echo
    echo "Checked Percolator $version$for_app: $newest_beta_tag's build $build, ready to publish as $tag."
    phase release done dry-run
    exit 0 # (the notes commit and tag are dropped on exit)
  fi
  push_release
  if [[ "$platform" == ios ]]; then publish_ios; else publish_release; fi
  exit 0
fi
if [[ "$platform" == ios ]]; then
  build_ios
  echo "$release_commit" > "$work/built"
  if ((dry_run)); then
    echo
    echo "Built and checked Percolator $version ($build) for iOS in $work. A release uploads it to TestFlight" \
      "(group $testflight_group, Beta App Review) and makes the GitHub Release $tag."
    phase release done dry-run
    exit 0 # (the release commit and tag are dropped on exit)
  fi
  push_release
  publish_ios
  exit 0
fi
echo "Percolator $display ($build), signed as $identity ($identity_hash)"

# 4. Archive the tagged commit and export (the version comes from the committed xcconfig); packages = the committed Package.resolved
# (#1216): a stale one fails the archive instead of re-resolving to versions nothing tested.
step archive "Archiving"
"$here/remove-stale-pbxproj.sh" "$root"
"$XCODEBUILD" archive \
  -project "$root/apps/mac/Percolator.xcodeproj" \
  -scheme Percolator \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -archivePath "$work/Percolator.xcarchive" \
  -clonedSourcePackagesDirPath "$release_root/SourcePackages" \
  -disableAutomaticPackageResolution \
  -skipPackagePluginValidation \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="Developer ID Application" \
  DEVELOPMENT_TEAM="$team" \
  OTHER_CODE_SIGN_FLAGS=--timestamp \
  CURRENT_PROJECT_VERSION="$build"

# Sparkle's tools come with the package the archive resolved; the Keychain's EdDSA key must be the xcconfig's, or
# generate_appcast would sign an update no installed copy accepts.
check_sparkle_key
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
step export "Exporting"
"$XCODEBUILD" -exportArchive \
  -archivePath "$work/Percolator.xcarchive" \
  -exportPath "$work/export" \
  -exportOptionsPlist "$work/ExportOptions.plist"
app="$work/export/Percolator.app"
[[ -d "$app" ]] || die "the export made no Percolator.app"

# #542: Xcode's Developer ID signing drops the stated get-task-allow false (Release.entitlements is their whole set), so
# the menu bar helper, then the app (its seal covers the helper), are re-signed with it; the checks below read the result.
# The app's own file (App.entitlements) adds the app group its Safari extension reaches it through (#1710).
for name in Release App; do [[ -f "$root/apps/mac/$name.entitlements" ]] || die "no apps/mac/$name.entitlements"; done
step sign "Signing the app and the menu bar helper with their entitlements"
for bundle in "$app/Contents/Helpers/Percolator Menu.app" "$app"; do
  signed_with="$root/apps/mac/Release.entitlements"
  [[ "$bundle" != "$app" ]] || signed_with="$root/apps/mac/App.entitlements"
  "$CODESIGN" --force --options runtime --timestamp --entitlements "$signed_with" --sign "$identity_hash" \
    "$bundle" || die "can't re-sign $(basename "$bundle")"
done

# Verify
step verify "Verifying the signature"
# The menu bar helper (#110) is an app bundle in Helpers: notarization wants it hardened-runtime signed like the rest.
# The browser host (#322) is one too, with its framework and four helper apps (Contents/Frameworks), each signed with
# its own entitlements (scripts/browser-host/sign.sh, install mode): every one must be hardened and free of
# get-task-allow, and the export's re-signing must have kept exactly what each needs (a helper that lost one crashes).
# Every helper app found there is checked, so a new one (an Alerts helper) can't ship unchecked.
browser_host="$app/Contents/Helpers/Percolator Browser Host.app"
browser_helpers="$browser_host/Contents/Frameworks"
helper_app() { echo "$browser_helpers/Percolator Browser Host Helper$1.app"; }
safari_extension="$app/Contents/PlugIns/PercolatorSafari.appex"
helpers=("$safari_extension" "$app/Contents/Helpers/percolatord" "$app/Contents/Helpers/percolator-pty-helper" "$app/Contents/Helpers/percolator-mcp" "$app/Contents/Helpers/percolator-sim-worker" "$app/Contents/Helpers/percolator-panels" "$app/Contents/Helpers/percolator-issue-link" "$app/Contents/Helpers/xcslot" "$app/Contents/Helpers/Percolator Menu.app" "$browser_host" "$browser_helpers/Chromium Embedded Framework.framework")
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
    "$safari_extension") echo "+com.apple.security.app-sandbox" ;; # (Safari ignores one without it)
    "$browser_host") echo "-$no_library_validation" ;;
    "$(helper_app "")") echo "-$no_library_validation" ;;
    "$(helper_app " (GPU)")") echo "+$unsigned_memory -$no_library_validation" ;;
    "$(helper_app " (Plugin)")") echo "+$jit +$unsigned_memory +$no_library_validation" ;;
    # The sandboxed renderer (#343) runs web content: JIT only, nothing that widens what injected code can map.
    "$(helper_app " (Renderer)")") echo "+$jit -$unsigned_memory -$no_library_validation" ;;
  esac
}
"$CODESIGN" --verify --deep --strict --verbose=2 "$app" || die "codesign --verify failed for Percolator.app"
# The bundled panels (#1433): files the script runner runs; without them the app ships none.
[[ -f "$app/Contents/Resources/bundled-panels/my-issues/panel.json" ]] || die "the bundled panels are missing from the app"
# The browsers' issue extension (#1709): Settings shows this folder to load.
[[ -f "$app/Contents/Resources/browser-extension/manifest.json" ]] || die "the browser extension is missing from the app"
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
# #1710: the Safari extension reaches the app over the app group both name in their Info.plist and are signed for.
[[ -f "$safari_extension/Contents/Resources/manifest.json" ]] || die "the Safari extension has no scripts"
for bundle in "$app" "$safari_extension"; do
  name=$(basename "$bundle")
  group=$("$PLISTBUDDY" -c "Print :PercolatorAppGroup" "$bundle/Contents/Info.plist" 2> /dev/null || true)
  entitlements=$("$CODESIGN" -d --entitlements - --xml "$bundle" 2> /dev/null) || die "codesign can't read the entitlements of $name"
  entitlements=$(tr -d ' \t\r\n' <<< "$entitlements")
  [[ "$group" == "$team".* && "$entitlements" == *"<key>com.apple.security.application-groups</key><array><string>$group</string></array>"* ]] ||
    die "$name isn't signed for the app group its Info.plist names ('$group')"
  [[ "$bundle" == "$app" || "$group" == "$app_group" ]] || die "$name's app group is '$group', the app's '$app_group'"
  app_group=$group
done
info="$app/Contents/Info.plist"
plist_value() { "$PLISTBUDDY" -c "Print :$1" "$info" 2> /dev/null || true; }
[[ $(plist_value SUFeedURL) == "$feed" ]] || die "SUFeedURL is '$(plist_value SUFeedURL)', expected $feed"
[[ $(plist_value SUPublicEDKey) == "$public_key" ]] ||
  die "SUPublicEDKey is '$(plist_value SUPublicEDKey)', expected Percolator.xcconfig's $public_key"
[[ $(plist_value CFBundleShortVersionString) == "$marketing" ]] ||
  die "CFBundleShortVersionString is '$(plist_value CFBundleShortVersionString)', expected $marketing"
[[ $(plist_value PercolatorBetaFeedURL) == "$beta_feed" ]] ||
  die "PercolatorBetaFeedURL is '$(plist_value PercolatorBetaFeedURL)', expected $beta_feed"
[[ $(plist_value CFBundleVersion) == "$build" ]] || die "CFBundleVersion is '$(plist_value CFBundleVersion)', expected $build"


# dSYMs (#720): every binary's, checked by UUID and kept in build/dsyms before notarization; uploaded as an asset of
# this release. docs/releasing.md.
step dsyms "Keeping the dSYMs"
dsyms_dir=${PERCOLATOR_DSYMS_DIR:-$root/build/dsyms}
PERCOLATOR_DSYMS_DIR=$dsyms_dir "$DSYMS" collect "$work/Percolator.xcarchive" "$app" "$build" ||
  die "the archive's dSYMs can't be kept (scripts/dsyms)"
dsyms_zip="$dsyms_dir/Percolator-$build.dSYMs.zip"
[[ -f "$dsyms_zip" ]] || die "scripts/dsyms kept no $dsyms_zip"

# Notarize, staple, DMG
notarize() { # notarize <file>
  local output status=0 id
  output=$(heartbeat "$current_phase" "$XCRUN" notarytool submit "$1" "${notary_auth[@]}" --wait 2>&1) ||
    status=$?
  echo "$output"
  if ((status != 0)) || ! grep -q 'status: Accepted' <<< "$output"; then
    id=$(sed -n 's/^[[:space:]]*id: //p' <<< "$output" | head -1)
    die "notarization of $(basename "$1") failed; see xcrun notarytool log ${id:-<id>} ${notary_auth[*]}"
  fi
}
# Apple can take a minute or more after Accepted to hand out the ticket: up to five minutes of tries.
staple() { # staple <file>
  local try tries=11
  for ((try = 1; ; try++)); do
    if "$XCRUN" stapler staple "$1"; then break; fi
    ((try < tries)) || die "can't staple Apple's ticket to $(basename "$1")"
    phase "$current_phase" progress "no ticket to staple yet ($try/$tries)"
    "$gh_sleep" 30
  done
  "$XCRUN" stapler validate "$1"
}
step notarize.app "Notarizing the app"
"$DITTO" -c -k --keepParent "$app" "$work/notarize.zip"
notarize "$work/notarize.zip"
staple "$app"
zip="$updates/Percolator-$version.zip"
"$DITTO" -c -k --keepParent "$app" "$zip"

step dmg "Making the DMG"
dmg="$work/Percolator-$version.dmg"
staging="$work/dmg"
mkdir -p "$staging"
"$DITTO" "$app" "$staging/Percolator.app"
ln -s /Applications "$staging/Applications"
"$HDIUTIL" create -volname Percolator -srcfolder "$staging" -ov -format UDZO "$dmg"
"$CODESIGN" --force --sign "$identity_hash" --timestamp "$dmg"
step notarize.dmg "Notarizing the DMG"
notarize "$dmg"
staple "$dmg"

step gatekeeper "Checking Gatekeeper"
"$SPCTL" -a -t exec -vv "$app" || die "Gatekeeper rejects the app"
"$SPCTL" -a -t open --context context:primary-signature -vv "$dmg" || die "Gatekeeper rejects the DMG"


make_appcast

# The assets exactly as verified, with their SHA-256: publishing (now or on a re-run) uploads these, never a rebuild.
assets="$work/assets"
mkdir -p "$assets"
stage "$zip" "$assets/Percolator-$version.zip"
stage "$dmg" "$assets/Percolator-$version.dmg"
((beta)) || stage "$dmg" "$assets/Percolator.dmg" # (the first-install link follows latest: never a beta)
stage "$updates/appcast.xml" "$assets/appcast.xml"
stage "$dsyms_zip" "$assets/Percolator-$build.dSYMs.zip"
while IFS= read -r name; do [[ -z "$name" ]] || stage "$updates/$name" "$assets/$name"; done <<< "$deltas"
{
  printf '%s\n' "Percolator-$version.zip" "Percolator-$version.dmg"
  ((beta)) || echo Percolator.dmg
  printf '%s\n' appcast.xml "Percolator-$build.dSYMs.zip"
  [[ -z "$deltas" ]] || printf '%s\n' "$deltas"
} | while IFS= read -r name; do
  echo "$(gh_sha256 "$assets/$name") $name"
done > "$work/assets.sha256"
echo "$release_commit" > "$work/built"

if ((dry_run)); then
  echo
  echo "Built and checked Percolator $version ($build) in $work. A release uploads to $tag on $repo:"
  sed 's/^[^ ]* /  /' "$work/assets.sha256"
  phase release done dry-run
  exit 0 # (the release commit and tag are dropped on exit)
fi

# 5. Push the tag; 6-7. draft, upload, publish
push_release
publish_release
