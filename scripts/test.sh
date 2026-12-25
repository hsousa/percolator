#!/usr/bin/env bash
# Run `swift test` for every Percolator package (or one), or one app lane. Plain `swift` and `xcodebuild`, as any project
# runs them (#1011): queueing, the build/test split, simulator isolation, VM UI tests and the test-result checks come
# from the xcslot shims on PATH (Percolator agents and terminals; user shims from Settings). Without shims everything
# runs unqueued, on the shared simulator of the named type.
#
# Usage:
#   scripts/test.sh                              all packages, then the browser host's C++ tests (not with extra args)
#   scripts/test.sh PercolatorCore                   one package (packages/<name>, else tools/<name>: ProjectFormatCheck)
#   scripts/test.sh PercolatorCore --filter Config   extra args go to `swift test` (--filter/--skip also skip the iOS build below)
#
# PercolatorProtocol, PercolatorClient and PercolatorUI also build for generic/platform=iOS after their tests
# (scripts/test-package.sh, ADR 0002); a failing iOS build fails the run.
#   scripts/test.sh PercolatorUI --build         build only (#753; verify lane `build:PercolatorUI`): sources + tests
#                                                (`swift build --build-tests`) and the iOS build, no tests run; takes no
#                                                other args
#   scripts/test.sh --guards                     verify lane `guards`: PercolatorProtocol filtered to
#                                                `affected-packages.sh --guards-filter`
#   scripts/test.sh BrowserHost                 only the browser host's C++ tests (scripts/browser-host/test.sh);
#                                                `--host` is the same. Queued with `xcslot run` when xcslot is on PATH.
#   scripts/test.sh --mac                        Mac app unit tests (extra args go to xcodebuild)
#   scripts/test.sh --ios                        iOS app unit tests (PercolatorCompanionTests) on a simulator of type
#                                                PERCOLATOR_IOS_DEVICE_TYPE (default "iPhone 17": the shim swaps in this
#                                                checkout's own); extra args go to xcodebuild; Debug only
#   scripts/test.sh --ui-ios                     iOS app UI tests (PercolatorCompanionUITests) on that simulator: builds
#                                                percolatord + percolator-ui-harness, runs the harness under a temp root
#                                                (TEST_RUNNER_PERCOLATOR_UI_HARNESS = its port, ..._TOKEN = its
#                                                bearer token), stops it after. Takes no screen.
#                                                PERCOLATOR_UI_HARNESS_BIN=<dir> skips the build (dir holds both
#                                                binaries); PERCOLATOR_UI_HARNESS_WAIT=<s> (60).
#   scripts/test.sh --ui                         Mac app UI tests: the shim runs them in a VM when this Mac has the
#                                                image, else on this screen only where allowed (apps/mac/UITests/AGENTS.md)
#
# Pipe through xcsift like the rest of the tooling:
#   scripts/test.sh 2>&1 | xcsift -f toon -E
# Exit 75 (queue full) stops at once; 124 (a hung run, killed: xcslot printed its hang report) wins over 1 (failures).
set -euo pipefail
# swiftc colors diagnostics even when piped; xcsift can't parse colored warnings and reports 0.
export NO_COLOR=1
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)
"$root/scripts/remove-stale-pbxproj.sh" "$root"
# A test.sh stopped mid-package (Ctrl-C, TERM) still reaps that package run's temp root (#462).
test_root=""
# --ui-ios: the fixture harness (stopped first, so it stops its daemons; the reap is the backstop).
harness_pid=""
stop_harness() {
  [[ -n "$harness_pid" ]] || return 0
  kill -TERM "$harness_pid" 2> /dev/null || true
  wait "$harness_pid" 2> /dev/null || true
  harness_pid=""
}
trap 'stop_harness; if [[ -n "$test_root" ]]; then "$root/scripts/reap-test-root.sh" "$test_root"; fi' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# has_test_scope <args...>: 0 when the caller selected tests (-only-testing[:…]), so the lane's default scope is dropped
# (xcodebuild unions every -only-testing).
has_test_scope() {
  local argument
  for argument in "$@"; do
    [[ "$argument" == -only-testing:* || "$argument" == -only-testing ]] && return 0
  done
  return 1
}
# Release refused: the unit tests are hosted by the Debug app only (TEST_HOST), so a Release run fails with an
# unrelated "bundle loader" error.
refuse_release() {
  local previous="" argument
  for argument in "$@"; do
    if [[ "$argument" == "-configuration=Release" || ( "$previous" == "-configuration" && "$argument" == "Release" ) ]]; then
      echo "test.sh: $lane_flag runs only in Debug (the unit tests are hosted by the Debug app); drop '-configuration Release'." >&2
      exit 2
    fi
    previous="$argument"
  done
}
if [[ $# -gt 0 && ( "$1" == "--ios" || "$1" == "--ui-ios" ) ]]; then
  lane_flag=$1
  shift
  refuse_release "$@"
  only=PercolatorCompanionTests
  [[ "$lane_flag" == --ui-ios ]] && only=PercolatorCompanionUITests
  if [[ "$lane_flag" == --ui-ios ]]; then
    # The runner (in the simulator) can't start processes: each test asks percolator-ui-harness on this Mac for a
    # fresh percolatord over loopback (apps/ios/AGENTS.md). Its daemons live under this run's temp root (reaped on exit).
    core="$root/packages/PercolatorCore"
    bin=${PERCOLATOR_UI_HARNESS_BIN:-}
    if [[ -z "$bin" ]]; then
      for product in percolatord percolator-ui-harness; do
        rc=0
        swift build --package-path "$core" --product "$product" || rc=$?
        [[ $rc -eq 0 ]] || { echo "test.sh: building $product failed" >&2; exit $rc; }
      done
      bin=$(swift build --package-path "$core" --show-bin-path)
    fi
    test_root=$(mktemp -d /tmp/pt-XXXXXX)
    # Its own process group (job control on for the launch): reap-test-root.sh spares test.sh's group, so a harness
    # killed outright would otherwise leave its daemons behind.
    set -m
    "$bin/percolator-ui-harness" --daemon "$bin/percolatord" --port-file "$test_root/harness.port" --home-root "$test_root" &
    harness_pid=$!
    set +m
    waited=0
    until [[ -s "$test_root/harness.port" ]]; do
      if ! kill -0 "$harness_pid" 2> /dev/null; then
        wait "$harness_pid" 2> /dev/null || true
        harness_pid=""
        echo "test.sh: percolator-ui-harness exited before listening" >&2
        exit 1
      fi
      # PERCOLATOR_UI_HARNESS_WAIT: seconds (default 60).
      if [[ $waited -ge $((${PERCOLATOR_UI_HARNESS_WAIT:-60} * 10)) ]]; then
        echo "test.sh: percolator-ui-harness did not listen in time" >&2
        exit 1
      fi
      sleep 0.1
      waited=$((waited + 1))
    done
    # xcodebuild hands TEST_RUNNER_* to the runner without the prefix. Port file = `<port> <token>` (#540: every
    # request needs the token).
    export TEST_RUNNER_PERCOLATOR_UI_HARNESS TEST_RUNNER_PERCOLATOR_UI_HARNESS_TOKEN
    read -r TEST_RUNNER_PERCOLATOR_UI_HARNESS TEST_RUNNER_PERCOLATOR_UI_HARNESS_TOKEN < "$test_root/harness.port"
  fi
  scope=("-only-testing:$only")
  has_test_scope "$@" && scope=()
  rc=0
  xcodebuild test -project "$root/apps/ios/PercolatorCompanion.xcodeproj" -scheme PercolatorCompanion \
    -destination "platform=iOS Simulator,name=${PERCOLATOR_IOS_DEVICE_TYPE:-iPhone 17}" -skipPackagePluginValidation \
    ${scope[@]+"${scope[@]}"} "$@" 2>&1 || rc=$?
  stop_harness
  exit $rc
fi
if [[ $# -gt 0 && ( "$1" == "--mac" || "$1" == "--ui" ) ]]; then
  lane_flag=$1
  shift
  target=PercolatorMacTests
  if [[ "$lane_flag" == --mac ]]; then
    refuse_release "$@"
  else
    target=PercolatorMacUITests
  fi
  scope=("-only-testing:$target")
  has_test_scope "$@" && scope=()
  rc=0
  xcodebuild test -project "$root/apps/mac/Percolator.xcodeproj" -scheme Percolator -destination 'platform=macOS' \
    -skipPackagePluginValidation ${scope[@]+"${scope[@]}"} "$@" 2>&1 || rc=$?
  exit $rc
fi
# The browser host's C++ unit tests (#322; helpers/browser-host, no CEF needed): clang, which no shim queues, so
# `xcslot run` when xcslot is on PATH (the shims dir holds it). Env-overridable for test-queue-wiring.sh.
browser_host_test=${PERCOLATOR_BROWSER_HOST_TEST:-$root/scripts/browser-host/test.sh}
run_browser_host() {
  echo "== BrowserHost"
  local rc=0
  if command -v xcslot > /dev/null 2>&1; then
    xcslot run --weight auto:1 --label "test BrowserHost" -- "$browser_host_test" || rc=$?
  else
    "$browser_host_test" || rc=$?
  fi
  [[ $rc -eq 75 ]] && { echo "test.sh: queue full (xcslot exit 75), stopping" >&2; exit 75; }
  return $rc
}
# --guards: the verify scope's `guards` lane (affected-packages.sh), Protocol filtered to the repo-wide guard suites.
if [[ $# -gt 0 && "$1" == "--guards" ]]; then
  shift
  [[ $# -eq 0 || ( $# -eq 2 && "$1" == --event-stream-output-path ) ]] \
    || { echo "test.sh: --guards takes no arguments but --event-stream-output-path <file> (got: $*)" >&2; exit 2; }
  # Every guard is CPU work: more at once only stretches each one's clock on a loaded Mac (#1554).
  export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:-8}
  set -- PercolatorProtocol --filter "$("$root/scripts/affected-packages.sh" --guards-filter)" "$@"
fi
if [[ $# -gt 0 && ( "$1" == "BrowserHost" || "$1" == "--host" ) ]]; then
  shift
  [[ $# -eq 0 ]] || { echo "test.sh: the browser host tests take no arguments (got: $*)" >&2; exit 2; }
  run_browser_host
  exit $?
fi
# A verify lane of affected-packages.sh with its own script: as a `swift test` arg it would run (and fail) every package.
for argument in "$@"; do
  if [[ "$argument" == --website ]]; then
    echo "test.sh: --website isn't a lane of this script; run scripts/website.sh build" >&2
    exit 2
  fi
done
packages=(PercolatorProtocol PercolatorSlots PercolatorCore PercolatorClient PercolatorUI ProjectFormatCheck)
# Shared with the iOS app (ADR 0002): each lane also builds the package for iOS.
ios_packages=(PercolatorProtocol PercolatorClient PercolatorUI)
host_tests=1
if [[ $# -gt 0 && "$1" != -* ]]; then
  packages=("$1")
  host_tests=0
  shift
fi
# --build (#753): build only, one named package, nothing else.
build_only=0
for argument in "$@"; do
  if [[ "$argument" == --build ]]; then
    if [[ $host_tests -eq 1 || $# -ne 1 ]]; then
      echo "test.sh: --build takes one package and no other args (scripts/test.sh <Package> --build)" >&2
      exit 2
    fi
    build_only=1
    set --
  fi
done
# --enable-code-coverage makes SwiftPM run its own whole-binary JSON export, unbounded: PercolatorUI's passes 5 GB in
# 3 s (#411). diff-coverage.sh instruments through -Xswiftc flags instead.
for argument in "$@"; do
  if [[ "$argument" == --enable-code-coverage ]]; then
    echo "test.sh: --enable-code-coverage is refused (SwiftPM's coverage export has no memory bound); use scripts/diff-coverage.sh" >&2
    exit 2
  fi
done
# Extra args (e.g. --filter) skip the browser host tests too.
[[ $# -gt 0 ]] && host_tests=0
# A run scoped by --filter/--skip is partial: no iOS build. Other args (diff-coverage's build flags and scratch path, the
# verify step, #604) keep it whole.
scoped=0
for argument in "$@"; do
  case "$argument" in --filter|--filter=*|--skip|--skip=*) scoped=1 ;; esac
done
# One filter over several packages: most have no match, which xcslot otherwise fails (#1602).
[[ $scoped -eq 1 && ${#packages[@]} -gt 1 ]] && export XCSLOT_ALLOW_NO_TESTS="${XCSLOT_ALLOW_NO_TESTS:-1}"
# 124 (a lane hung and was killed) wins over 1 (failures) in the final status.
status=0
for package in "${packages[@]}"; do
  # Tooling packages (ADR 0011: ProjectFormatCheck, the app projects' guard) live under tools/.
  dir="$root/packages/$package"
  [[ -d "$dir" ]] || dir="$root/tools/$package"
  [[ -d "$dir" ]] || continue
  echo "== $package"
  rc=0
  lane_flags=()
  [[ $scoped -eq 0 && " ${ios_packages[*]} " == *" $package "* ]] && lane_flags=(--ios)
  [[ $build_only -eq 1 ]] && lane_flags+=(--build-only)
  # One temp root per package run (tests' TempDir, fake executables): whatever the run leaves there, processes
  # included, is reaped once it ends however it ended (#462). Short: Unix socket paths under it stay < 104 bytes.
  test_root=$(mktemp -d /tmp/pt-XXXXXX)
  PERCOLATOR_TEST_ROOT="$test_root" "$root/scripts/test-package.sh" ${lane_flags[@]+"${lane_flags[@]}"} "$dir" "$@" || rc=$?
  "$root/scripts/reap-test-root.sh" "$test_root"
  test_root=""
  if [[ $rc -eq 75 ]]; then
    echo "test.sh: queue full (xcslot exit 75), stopping" >&2
    exit 75
  elif [[ $rc -eq 124 ]]; then
    status=124
  elif [[ $rc -ne 0 && $status -eq 0 ]]; then
    status=1
  fi
done
if [[ $host_tests -eq 1 ]]; then
  rc=0
  run_browser_host || rc=$?
  if [[ $rc -eq 124 ]]; then status=124; elif [[ $rc -ne 0 && $status -eq 0 ]]; then status=1; fi
fi
exit $status
