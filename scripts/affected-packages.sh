#!/usr/bin/env bash
# Verify lanes for a set of changed paths (#604): a package's own changes plus its dependents per the layering, the app
# and browser host lanes, the script tests, and the repo-wide guard suites for every change. Used by /ptr:issue and
# /ptr:done to scope verification.
#
# Usage:
#   scripts/affected-packages.sh                     branch since its merge-base with origin/main + uncommitted + untracked
#   scripts/affected-packages.sh --base <ref>        since <ref> instead (+ uncommitted + untracked)
#   scripts/affected-packages.sh --range <a>..<b>    committed changes between two refs only
#   scripts/affected-packages.sh -- <path>...        exactly these paths (e.g. a rebase's conflicted files)
#   scripts/affected-packages.sh --guards-filter     the guards lane's `swift test --filter` regex
#
# Output, one lane per line, in this order (nothing when nothing changed):
#   all                  scripts/test.sh (every package + browser host; guards included). Replaces the next four kinds.
#   <Package>            one package: PercolatorProtocol PercolatorSlots PercolatorCore PercolatorClient PercolatorUI
#                        ProjectFormatCheck
#   guards               PercolatorProtocol filtered to `--guards-filter`: the repo-wide guard suites (they scan AGENTS.md
#                        files, manifests and every package's tests, so any change can break them) and the Protocol suites
#                        reading files outside the package (BrowserRemoteInputTests: helpers/browser-host; LoopbackSourceTests: every Swift file)
#   --host               scripts/test.sh lane
#   build:PercolatorUI   `scripts/test.sh PercolatorUI --build`: sources + tests built (macOS, iOS), no tests run (#753)
#   build:--ios          `scripts/build.sh --ios`: the iOS app built, no tests run. Each build lane is dropped when its
#                        full lane (PercolatorUI, --ios) is printed.
#   --mac --ios          scripts/test.sh lanes
#   scripts/tests/<t>.sh a script test to run
# Exit: 0, 2 usage error or a failing git call (never an empty "nothing affected").
set -euo pipefail

# A test that reads a file outside its own package adds that path's row below (or its suite here, when in Protocol).
guards_filter='AgentsDocSizeGuardTests|LayeringGuardTests|SuiteTimeLimitGuardTests|CancellableWaitGuardTests|WallClockWaitGuardTests|IndexAfterExpectGuardTests|SpawnInheritanceGuardTests|BlockingIOGuardTests|ManualClockSyncTests|BrowserRemoteInputTests|LoopbackSourceTests'
mode=default base="" range=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --base) base="$2"; shift 2 ;;
    --range) range="$2"; mode=range; shift 2 ;;
    --) mode=paths; shift; break ;;
    --guards-filter) echo "$guards_filter"; exit 0 ;;
    -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
    *) echo "affected-packages: unknown argument $1" >&2; exit 2 ;;
  esac
done
[[ $mode != range || "$range" == *..* ]] || { echo "affected-packages: --range takes <a>..<b>" >&2; exit 2; }
root=$(git rev-parse --show-toplevel)

changed() {
  case $mode in
    paths) [[ $# -eq 0 ]] || printf '%s\n' "$@" ;;
    range) git -C "$root" diff --name-only --no-renames "$range" || return ;;
    default)
      [[ -n "$base" ]] || base=$(git -C "$root" merge-base HEAD origin/main) || return
      git -C "$root" diff --name-only --no-renames "$base" || return
      git -C "$root" ls-files --others --exclude-standard || return ;;
  esac
}
# Collected first: a failing git call (bad ref, no origin/main) must stop the run, not read as no changes.
paths=$(changed "$@") || { echo "affected-packages: listing the changed paths failed" >&2; exit 2; }

# Flags per lane; packages in layering order.
packages=(PercolatorProtocol PercolatorSlots PercolatorCore PercolatorClient PercolatorUI ProjectFormatCheck)
lane_all=0 lane_guards=0 lane_host=0 lane_mac=0 lane_ios=0 build_ui=0 build_ios=0
hit=" " script_tests=" "
add() { local p; for p in "$@"; do [[ "$hit" == *" $p "* ]] || hit="$hit$p "; done; }
add_tests_naming() { # the script tests that run scripts/<name> ("../<name>" or "scripts/<name>" in them); "" = all
  local test name=$1
  for test in "$root"/scripts/tests/test-*.sh; do
    [[ -f "$test" ]] || continue
    [[ -z "$name" ]] || grep -qE "(\.\./|scripts/)${name//./\\.}([^[:alnum:]_.-]|$)" "$test" || continue
    test=${test#"$root"/}
    [[ "$script_tests" == *" $test "* ]] || script_tests="$script_tests$test "
  done
}

while IFS= read -r path; do
  [[ -n "$path" ]] || continue
  lane_guards=1
  case "$path" in
    # (`*` in a case pattern crosses `/`: package dirs come before the top-level packages/*.yml row.)
    # Agent docs are excluded from every target (root AGENTS.md doc rules): only the guards read them (#790).
    */AGENTS.md|*/CLAUDE.md) ;;
    # Wire changes (#753): what imports Protocol is tested (Core, Client), what only compiles against it is built (UI and
    # the apps; the Mac app by verify's build.sh). Manifest, lint configs: everything.
    packages/PercolatorProtocol/Sources/*|packages/PercolatorProtocol/Tests/*)
      add PercolatorProtocol PercolatorCore PercolatorClient; build_ui=1 build_ios=1 ;;
    packages/PercolatorProtocol/*|.swiftlint.yml) lane_all=1 lane_mac=1 lane_ios=1 ;;
    # xcslot's cold detection (#751): its live check against real Xcode too.
    packages/PercolatorSlots/Sources/Slots/BuildState.swift|packages/PercolatorSlots/Sources/xcslot/ColdStateCommand.swift)
      add PercolatorSlots PercolatorCore
      cold="scripts/tests/test-xcslot-cold.sh"
      [[ ! -f "$root/$cold" || "$script_tests" == *" $cold "* ]] || script_tests="$script_tests$cold " ;;
    packages/PercolatorSlots/*) add PercolatorSlots PercolatorCore ;;
    packages/PercolatorCore/*) add PercolatorCore ;;
    # Core depends on Client (PercolatorMCPKit, PercolatorUIHarnessKit, Core tests).
    packages/PercolatorClient/*) add PercolatorClient PercolatorCore PercolatorUI; lane_mac=1 lane_ios=1 ;;
    packages/PercolatorUI/*) add PercolatorUI; lane_mac=1 lane_ios=1 ;;
    packages/*/*) ;;
    packages/*.yml) lane_all=1 lane_mac=1 lane_ios=1 ;;
    tools/ProjectFormatCheck/*|apps/Percolator.xcworkspace/*) add ProjectFormatCheck ;;
    apps/mac/Scripts/*) lane_mac=1; add PercolatorCore ;;  # LaunchEffectsTests reads embed-daemon.sh
    apps/mac/*) lane_mac=1; [[ "$path" != *.xcodeproj/* ]] || add ProjectFormatCheck ;;
    apps/ios/*) lane_ios=1; [[ "$path" != *.xcodeproj/* ]] || add ProjectFormatCheck ;;
    helpers/browser-host/*|scripts/browser-host/*) lane_host=1 ;;
    # This repo's disk.disposable rules (#807): Core RepoDisposableRulesTests and test-gc.sh read both.
    .percolator.json|.gitignore)
      add PercolatorCore
      gc_test="scripts/tests/test-gc.sh"
      [[ ! -f "$root/$gc_test" || "$script_tests" == *" $gc_test "* ]] || script_tests="$script_tests$gc_test " ;;
    scripts/tests/*/*) add_tests_naming "" ;;  # a helper shared by the script tests: all of them
    scripts/tests/*.sh)  # a deleted test is no lane
      [[ ! -f "$root/$path" || "$script_tests" == *" $path "* ]] || script_tests="$script_tests$path " ;;
    scripts/*.md) ;;
    scripts/*) name=${path#scripts/}; add_tests_naming "${name%%/*}" ;;
  esac
done <<< "$paths"

if [[ $lane_all -eq 1 ]]; then
  echo all
else
  for package in "${packages[@]}"; do [[ "$hit" == *" $package "* ]] && echo "$package"; done
  [[ $lane_guards -eq 1 ]] && echo guards
  [[ $lane_host -eq 1 ]] && echo --host
  [[ $build_ui -eq 1 && "$hit" != *" PercolatorUI "* ]] && echo build:PercolatorUI
  [[ $build_ios -eq 1 && $lane_ios -eq 0 ]] && echo build:--ios
fi
[[ $lane_mac -eq 1 ]] && echo --mac
[[ $lane_ios -eq 1 ]] && echo --ios
[[ "$script_tests" == " " ]] || printf '%s\n' $script_tests | sort
exit 0
