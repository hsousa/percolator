#!/usr/bin/env bash
# Verify lanes for a set of changed paths (#604): a package's own changes plus its dependents per the layering, the app
# and browser host lanes, the script tests, and the repo-wide guard suites for every change they read. Used by /ptr:issue
# and queue-verify.sh to scope verification.
#
# Usage:
#   scripts/affected-packages.sh                     branch since its merge-base with origin/main + uncommitted + untracked
#   scripts/affected-packages.sh --base <ref>        since <ref> instead (+ uncommitted + untracked)
#   scripts/affected-packages.sh --range <a>..<b>    committed changes between two refs only
#   scripts/affected-packages.sh -- <path>...        exactly these paths (e.g. a rebase's conflicted files)
#   scripts/affected-packages.sh --rebase <a>..<b>   after a rebase (#838, queue-verify.sh): what main's new commits <a>..<b> and
#                                                    the branch (default mode) can have broken together, see below
#   scripts/affected-packages.sh --guards-filter     the guards lane's `swift test --filter` regex
#   scripts/affected-packages.sh --packages          every package lane
#   scripts/affected-packages.sh --everything        every lane but `all`, `guards` and `build:*`, which these contain
#                                                    (queue-verify.sh checking main alone)
#
# Output, one lane per line, in this order (nothing when nothing changed):
#   all                  scripts/test.sh (every package + browser host; guards included). Replaces the next five kinds.
#   <Package>            one package: PercolatorProtocol PercolatorSlots PercolatorCore PercolatorClient PercolatorUI
#                        ProjectFormatCheck
#   guards               `scripts/test.sh --guards`: PercolatorProtocol filtered to `--guards-filter`: the repo-wide guard suites (they scan every
#                        AGENTS.md and packages/, apps/, tools/, helpers/: nothing else adds this lane) and the Protocol
#                        suites reading files outside the package (BrowserRemoteInputTests: helpers/browser-host;
#                        LoopbackSourceTests: every Swift file; PackageResolvedGuardTests: manifests, resolved
#                        files and .gitignore, which adds this lane too)
#   --host               scripts/test.sh lane
#   build:PercolatorUI   `scripts/test.sh PercolatorUI --build`: sources + tests built (macOS, iOS), no tests run (#753)
#   build:--ios          `scripts/build.sh --ios`: the iOS app built, no tests run
#   build:--mac          `scripts/build.sh`: the Mac app built (Protocol sources: the app compiles them; Core/Slots
#                        manifests: its embed phase builds their products; the issue extension's files, which it ships; Client, UI and the app print --mac, whose
#                        xcodebuild test builds the same app). Each build lane is dropped when its
#                        full lane (PercolatorUI, --ios, --mac) is printed.
#   --mac --ios          scripts/test.sh lanes
#   --website            `scripts/website.sh build` (Astro build, zero warnings, internal link check): website/,
#                        release-notes/ (the release notes page), scripts/website.sh; never a Swift lane (#1179)
#   scripts/tests/<t>.sh a script test to run
# --rebase prints the lanes both sides print (`all` = every lane of the other side; a build lane and its full lane are
# one lane), each at compile level unless both sides touched that code: <Package> when both touched its dir (or a file
# its tests read: .percolator.json/.gitignore, apps/mac/Scripts -> Core; app projects, workspace -> ProjectFormatCheck), else
# build:<Package> (`scripts/test.sh <Package> --build`); --mac / --ios when both touched the app, else build:--mac /
# build:--ios; guards, --host, --website and script tests as they are. Order: packages, guards, --host, Mac, iOS,
# website, script tests.
# Exit: 0, 2 usage error or a failing git call (never an empty "nothing affected").
set -euo pipefail

# A test that reads a file outside its own package adds that path's row below (or its suite here, when in Protocol).
guards_filter='AgentsDocSizeGuardTests|LayeringGuardTests|SuiteTimeLimitGuardTests|CancellableWaitGuardTests|WallClockWaitGuardTests|IndexAfterExpectGuardTests|SpawnInheritanceGuardTests|BlockingIOGuardTests|TestWindowReleaseGuardTests|TestWindowGuardTests|ManualClockSyncTests|BrowserRemoteInputTests|LoopbackSourceTests|PackageResolvedGuardTests|EmptyStateFillGuardTests|PaletteCheckmarkGuardTests|SafeAreaBarScrollGuardTests|StringCatalogGuardTests|TranscriptStyleLiteralGuardTests'
mode=default base="" range=""
# Packages in layering order.
packages=(PercolatorProtocol PercolatorSlots PercolatorCore PercolatorClient PercolatorUI ProjectFormatCheck)
while [[ $# -gt 0 ]]; do
  case "$1" in
    --base) base="$2"; shift 2 ;;
    --range) range="$2"; mode=range; shift 2 ;;
    --rebase) range="$2"; mode=rebase; shift 2 ;;
    --) mode=paths; shift; break ;;
    --guards-filter) echo "$guards_filter"; exit 0 ;;
    --packages) printf '%s\n' "${packages[@]}"; exit 0 ;;
    --everything) mode=everything; shift ;;
    -h|--help) sed -n '2,43p' "$0"; exit 0 ;;
    *) echo "affected-packages: unknown argument $1" >&2; exit 2 ;;
  esac
done
[[ $mode == default || $mode == paths || $mode == everything || "$range" == *..* ]] || { echo "affected-packages: --$mode takes <a>..<b>" >&2; exit 2; }
root=$(git rev-parse --show-toplevel)

if [[ $mode == everything ]]; then
  printf '%s\n' "${packages[@]}" --host --mac --ios --website
  for test in "$root"/scripts/tests/test-*.sh; do [[ ! -f "$test" ]] || echo "${test#"$root"/}"; done
  exit 0
fi

branch_paths() { # the branch since its merge-base (or --base) + uncommitted + untracked
  [[ -n "$base" ]] || base=$(git -C "$root" merge-base HEAD origin/main) || return
  git -C "$root" diff --name-only --no-renames "$base" || return
  git -C "$root" ls-files --others --exclude-standard || return
}
range_paths() { git -C "$root" diff --name-only --no-renames "$range"; }

# lanes <paths, one per line>: the lanes for these paths, one per line (the output described above, minus --rebase).
lanes() {
  local path name cold gc_test package
  local lane_all=0 lane_guards=0 lane_host=0 lane_mac=0 lane_ios=0 lane_website=0 build_ui=0 build_ios=0 build_mac=0
  local hit=" " script_tests=" "
  add() { local p; for p in "$@"; do [[ "$hit" == *" $p "* ]] || hit="$hit$p "; done; }
  add_tests_naming() { # the script tests that run scripts/<name> ("../<name>" or "scripts/<name>" in them); "" = all;
    # with a second argument, those naming that literal path instead
    local test name=$1 pattern
    pattern="(\.\./|scripts/)${name//./\\.}([^[:alnum:]_.-]|$)"
    [[ $# -lt 2 ]] || pattern="${2//./\\.}([^[:alnum:]_.-]|$)"
    for test in "$root"/scripts/tests/test-*.sh; do
      [[ -f "$test" ]] || continue
      [[ -z "$name" ]] || grep -qE "$pattern" "$test" || continue
      test=${test#"$root"/}
      [[ "$script_tests" == *" $test "* ]] || script_tests="$script_tests$test "
    done
  }
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    # What the guard suites read (#838): every AGENTS.md and the code trees; docs, release notes, scripts, commands no.
    case "$path" in
      AGENTS.md|*/AGENTS.md|packages/*|apps/*|tools/*|helpers/*|.gitignore) lane_guards=1 ;;
    esac
    case "$path" in
      # (`*` in a case pattern crosses `/`: package dirs come before the top-level packages/*.yml row.)
      # Agent docs are excluded from every target (root AGENTS.md doc rules): only the guards read them (#790).
      */AGENTS.md|*/CLAUDE.md) ;;
      # Wire changes (#753): what imports Protocol is tested (Core, Client), what only compiles against it is built (UI and
      # the apps). Manifest, lint configs: everything.
      packages/PercolatorProtocol/Sources/*|packages/PercolatorProtocol/Tests/*)
        add PercolatorProtocol PercolatorCore PercolatorClient; build_ui=1 build_ios=1 build_mac=1 ;;
      # A resolved file (#1216) pins only its own package's build: dependents and apps resolve with their own.
      packages/*/Package.resolved) name=${path#packages/}; add "${name%%/*}" ;;
      packages/PercolatorProtocol/*|.swiftlint.yml) lane_all=1 lane_mac=1 lane_ios=1 ;;
      # xcslot's cold detection (#751): its live check against real Xcode too.
      packages/PercolatorSlots/Sources/Slots/BuildState.swift|packages/PercolatorSlots/Sources/xcslot/ColdStateCommand.swift)
        add PercolatorSlots PercolatorCore
        cold="scripts/tests/test-xcslot-cold.sh"
        [[ ! -f "$root/$cold" || "$script_tests" == *" $cold "* ]] || script_tests="$script_tests$cold " ;;
      # The Mac app only embeds the daemon and xcslot its script phase builds: their own lanes compile them, but a
      # manifest can rename the products embed-daemon.sh picks.
      packages/PercolatorSlots/Package.swift) add PercolatorSlots PercolatorCore; build_mac=1 ;;
      packages/PercolatorCore/Package.swift) add PercolatorCore; build_mac=1 ;;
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
      helpers/browser-host/*) lane_host=1 ;;
      # The test of the live pages' check (#1708) runs it with github.js on the saved pages.
      # The Mac app ships it as an extension too (#1709, embed-daemon.sh).
      helpers/issue-section/*.js)
        lane_host=1 build_mac=1; add_tests_naming x helpers/issue-section/tests/live_check.swift; add_tests_naming chromium-extension.sh; add_tests_naming safari-extension.sh ;;
      helpers/issue-section/*) lane_host=1; add_tests_naming x helpers/issue-section/tests/live_check.swift ;;
      # BrowserRegistrationTests (Client) reads the manifest and keys.
      helpers/chromium-extension/tests/*) lane_host=1 ;;
      # Safari's ships its content.js and icons too (#1710).
      helpers/chromium-extension/*) lane_host=1 build_mac=1; add PercolatorClient; add_tests_naming chromium-extension.sh; add_tests_naming safari-extension.sh ;;
      helpers/safari-extension/tests/*) lane_host=1 ;;
      helpers/safari-extension/*) lane_host=1 build_mac=1; add_tests_naming safari-extension.sh ;;
      scripts/safari-extension.sh) build_mac=1; add_tests_naming safari-extension.sh ;;
      scripts/chromium-extension.sh) build_mac=1; add_tests_naming chromium-extension.sh ;;
      scripts/browser-host/*) lane_host=1; add_tests_naming "${path#scripts/}" ;;  # test-cef-check.sh: fetch-cef.sh
      scripts/ghostty-vt/*) add PercolatorCore ;;  # GhosttyVtSmokeTests reads the pin
      # This repo's disk.disposable rules (#807): Core RepoDisposableRulesTests and test-gc.sh read both.
      .percolator.json|.gitignore)
        add PercolatorCore
        gc_test="scripts/tests/test-gc.sh"
        [[ ! -f "$root/$gc_test" || "$script_tests" == *" $gc_test "* ]] || script_tests="$script_tests$gc_test " ;;
      # The site (#1179): its own lane only; its scripts also run the script tests naming them (test-website.sh).
      website/scripts/*) lane_website=1; add_tests_naming x "$path" ;;
      # The docs pages (#1413): test-docs.sh checks every page's covers patterns against this checkout.
      website/src/content/docs/*)
        lane_website=1
        docs_test="scripts/tests/test-docs.sh"
        [[ ! -f "$root/$docs_test" || "$script_tests" == *" $docs_test "* ]] || script_tests="$script_tests$docs_test " ;;
      website/*|release-notes/*) lane_website=1 ;;
      scripts/website.sh) lane_website=1; add_tests_naming website.sh ;;
      scripts/tests/*/*) add_tests_naming "" ;;  # a helper shared by the script tests: all of them
      scripts/tests/*.sh)  # a deleted test is no lane
        [[ ! -f "$root/$path" || "$script_tests" == *" $path "* ]] || script_tests="$script_tests$path " ;;
      scripts/*.md) ;;
      scripts/*) name=${path#scripts/}; add_tests_naming "${name%%/*}" ;;
    esac
  done <<< "$1"

  if [[ $lane_all -eq 1 ]]; then
    echo all
  else
    for package in "${packages[@]}"; do [[ "$hit" == *" $package "* ]] && echo "$package"; done
    [[ $lane_guards -eq 1 ]] && echo guards
    [[ $lane_host -eq 1 ]] && echo --host
    [[ $build_ui -eq 1 && "$hit" != *" PercolatorUI "* ]] && echo build:PercolatorUI
    [[ $build_ios -eq 1 && $lane_ios -eq 0 ]] && echo build:--ios
    [[ $build_mac -eq 1 && $lane_mac -eq 0 ]] && echo build:--mac
  fi
  [[ $lane_mac -eq 1 ]] && echo --mac
  [[ $lane_ios -eq 1 ]] && echo --ios
  [[ $lane_website -eq 1 ]] && echo --website
  [[ "$script_tests" == " " ]] || printf '%s\n' $script_tests | sort
  return 0
}

# keys <lanes>: one lane per word, a build lane as its full lane, `all` as every lane it stands for.
keys() {
  local lane out=" "
  for lane in $1; do
    case "$lane" in
      all) out="$out${packages[*]} guards --host " ;;
      build:*) out="$out${lane#build:} " ;;
      *) out="$out$lane " ;;
    esac
  done
  echo "$out"
}
# dirs <paths>: the code dirs touched (" packages/X apps/mac helpers/browser-host ... "); agent docs are no code. A file
# a lane's tests read from outside its dir counts as that lane's dir too (the rows above that add a package for it).
dirs() {
  local path rest out=" "
  while IFS= read -r path; do
    case "$path" in
      */AGENTS.md|*/CLAUDE.md) continue ;;
      .percolator.json|.gitignore) out="${out}packages/PercolatorCore " ;;
      apps/mac/Scripts/*|scripts/ghostty-vt/*) out="${out}packages/PercolatorCore " ;;
      helpers/chromium-extension/*) out="${out}packages/PercolatorClient " ;;
      apps/Percolator.xcworkspace/*|apps/*.xcodeproj/*) out="${out}tools/ProjectFormatCheck " ;;
    esac
    case "$path" in
      packages/*/*|tools/*/*|apps/*/*) rest=${path#*/}; out="$out${path%%/*}/${rest%%/*} " ;;
      helpers/browser-host/*|helpers/issue-section/*|helpers/chromium-extension/*|helpers/safari-extension/*|scripts/browser-host/*) out="${out}helpers/browser-host " ;;
    esac
  done <<< "$1"
  echo "$out"
}

if [[ $mode == rebase ]]; then
  # Collected first: a failing git call (bad ref, no origin/main) must stop the run, not read as no changes.
  main=$(range_paths) || { echo "affected-packages: listing main's changed paths failed" >&2; exit 2; }
  branch=$(branch_paths) || { echo "affected-packages: listing the branch's changed paths failed" >&2; exit 2; }
  main_keys=$(keys "$(lanes "$main")") branch_keys=$(keys "$(lanes "$branch")")
  main_dirs=$(dirs "$main") branch_dirs=$(dirs "$branch")
  shared() { [[ "$main_keys" == *" $1 "* && "$branch_keys" == *" $1 "* ]]; }
  both() { [[ "$main_dirs" == *" $1 "* && "$branch_dirs" == *" $1 "* ]]; }
  for package in "${packages[@]}"; do
    shared "$package" || continue
    dir=packages/$package
    [[ $package != ProjectFormatCheck ]] || dir=tools/$package
    if both "$dir"; then echo "$package"; else echo "build:$package"; fi
  done
  shared guards && echo guards
  shared --host && echo --host
  if shared --mac; then if both apps/mac; then echo --mac; else echo build:--mac; fi; fi
  if shared --ios; then if both apps/ios; then echo --ios; else echo build:--ios; fi; fi
  shared --website && echo --website
  for lane in $main_keys; do [[ $lane != scripts/* ]] || ! shared "$lane" || echo "$lane"; done
  exit 0
fi

case $mode in
  paths) paths=$([[ $# -eq 0 ]] || printf '%s\n' "$@") ;;
  range) paths=$(range_paths) || { echo "affected-packages: listing the changed paths failed" >&2; exit 2; } ;;
  default) paths=$(branch_paths) || { echo "affected-packages: listing the changed paths failed" >&2; exit 2; } ;;
esac
lanes "$paths"
