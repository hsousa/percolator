#!/usr/bin/env bash
# Run `swift test` for every Percolator package (or one).
#
# Usage:
#   scripts/test.sh                              all packages, then the browser host's C++ tests (not with extra args)
#   scripts/test.sh PercolatorCore                   one package (packages/<name>, else tools/<name>: ProjectFormatCheck)
#   scripts/test.sh PercolatorCore --filter Config   extra args go to `swift test` (--filter/--skip also skip the iOS build below)
# Each package queues with `--weight auto:1` (#687: its run history's weight, 1 until enough runs), label `test <pkg>`,
# or `test <pkg> (scoped)` with --filter/--skip.
#
# PercolatorProtocol, PercolatorClient and PercolatorUI also build for generic/platform=iOS after their tests, in the same
# ticket (scripts/test-package.sh, ADR 0002); a failing iOS build fails the run.
#   scripts/test.sh PercolatorUI --build         build only (#753; verify lane `build:PercolatorUI`): sources + tests
#                                                (`swift build --build-tests`) and the iOS build, no tests run; label
#                                                `build <pkg>`; takes no other args
#   scripts/test.sh BrowserHost                  only the browser host's C++ tests (scripts/browser-host/test.sh);
#                                                `--host` is the same. Queued like a package (auto:1).
#   scripts/test.sh --mac                        Mac app unit tests (xcodebuild; extra args go to xcodebuild)
#   scripts/test.sh --ios                        iOS app unit tests (PercolatorCompanionTests) on this worktree's own simulator
#                                                (scripts/ios-simulator.sh); extra args go to xcodebuild; Debug only
#   scripts/test.sh --ui-ios                     iOS app UI tests (PercolatorCompanionUITests) on that simulator: builds
#                                                percolatord + percolator-ui-harness, runs the harness under a temp root
#                                                (TEST_RUNNER_PERCOLATOR_UI_HARNESS = its port, ..._TOKEN = its
#                                                bearer token), stops it after. Takes no
#                                                screen; any agent may run it. PERCOLATOR_UI_HARNESS_BIN=<dir> skips the
#                                                build (dir holds both binaries); PERCOLATOR_UI_HARNESS_WAIT=<s> (60).
#   scripts/test.sh --ui                         Mac app UI tests: in the Tart VM (scripts/test-vm.sh) when this Mac has
#                                                one, else on this Mac's own screen. PERCOLATOR_UI=vm|local|auto overrides
#                                                (local is refused without PERCOLATOR_ALLOW_LOCAL=1: it takes over the screen)
#                                                (auto is the default; CI set, or running inside the VM, means local).
# --ios, --ui-ios and local --ui (#684): `xcodebuild build-for-testing` under an xcode ticket (auto:1, label
# `build <lane>`; iOS then boots the simulator under `boot <lane>`), then `test-without-building` without one: pool
# `tests` (iOS: no build budget; the simulator's device lease) or `screen` (local --ui, budget 1), label `test <lane>`.
# Test-only args (scripts/test-args.sh) skip the build step; the test step gets them all. The VM lane: test-vm.sh.
#
# Pipe through xcsift like the rest of the tooling:
#   scripts/test.sh 2>&1 | xcsift -f toon -E
#
# Run cap per lane (xcslot kills a run past it, exit 124): PERCOLATOR_TEST_MAX_RUN_<LANE> > PERCOLATOR_TEST_MAX_RUN >
# lane default (--ui: 3h) > xcslot's own (XCSLOT_MAX_RUN, else 60m). <LANE> = package name upper-cased
# (PERCOLATORCORE), BROWSERHOST, MAC, IOS, UI_IOS, UI. Durations as xcslot: 90, 90s, 30m, 2h; 0 = no cap. Invalid → exit 2.
# Split lanes: the cap is the test step's (build/boot keep xcslot's). The VM --ui lane passes the UI cap to test-vm.sh
# as PERCOLATOR_VM_MAX_RUN (its test step; default 3h there).
# On exit 124 this run's newest hang report for the step's label (`test|build|boot <lane>`, VM lane `ui vm`,
# `boot ui vm`, `build ui vm`) is named, with the tests it saw start but not finish.
set -euo pipefail
# swiftc colors diagnostics even when piped; xcsift can't parse colored warnings and reports 0.
export NO_COLOR=1
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)
# split_test_args, has_test_scope (#684).
source "$root/scripts/test-args.sh"
# A build folder for xcslot's cold detection (#751) is set per package lane only; an inherited one never applies here.
unset XCSLOT_BUILD_DIR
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
# run_tests' copy of an xcodebuild test step's output.
tests_log=""
trap 'stop_harness; [[ -z "$tests_log" ]] || rm -f "$tests_log"; if [[ -n "$test_root" ]]; then "$root/scripts/reap-test-root.sh" "$test_root"; fi' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
# Hang reports stamped before this run (`<pool>-<seq>-<pid>-<yyyyMMdd-HHmmss>.txt`, local time) are not ours.
run_stamp=$(date +%Y%m%d-%H%M%S)

# limit_for <lane> [default]: sets `limit` to the cap ("" = none) and `limits` to (XCSLOT_MAX_RUN=<v>) or (). Env, not
# --max-run: an older xcslot on PATH rejects the flag (exit 64) and ignores the variable.
limit_for() {
  local lane name value=""
  lane=$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')
  for name in "PERCOLATOR_TEST_MAX_RUN_$lane" PERCOLATOR_TEST_MAX_RUN; do
    value=${!name:-}
    [[ -n "$value" ]] && break
  done
  if [[ -n "$value" && ! "$value" =~ ^[0-9]+[smh]?$ ]]; then
    echo "test.sh: $name='$value' is not a duration (90, 90s, 30m, 2h; 0 = no cap)" >&2
    exit 2
  fi
  value=${value:-${2:-}}
  limit=$value
  limits=()
  [[ -n "$value" ]] && limits=("XCSLOT_MAX_RUN=$value")
  return 0
}

# run_tests <label> <command...>: an xcodebuild test step (output merged 2>&1 through tee); sets `rc`. xcodebuild
# relaunches a crashed test host ("Restarting after unexpected exit, crash, or test timeout") and, when the relaunch
# passes, never counts the crash as a failure and exits 0, so such a step exits 1 here (#882). The notice is an `error:`
# line: xcsift keeps it.
run_tests() {
  local label=$1
  shift
  tests_log=$(mktemp -t percolator-tests)
  set +e
  "$@" 2>&1 | tee "$tests_log"
  rc=${PIPESTATUS[0]}
  set -e
  if [[ $rc -eq 0 ]] && grep -q 'Restarting after unexpected exit' "$tests_log"; then
    echo "error: test.sh: $label: the test host crashed and was relaunched (\"Restarting after unexpected exit\" above: the test it names was running, not necessarily the cause); xcodebuild did not count it as a failure" >&2
    rc=1
  fi
  rm -f "$tests_log"
  tests_log=""
}

# report_hang <label> [more labels]: after xcslot exit 124, names this run's newest hang report for any of those ticket
# labels (the header's `label: <label>` line; the VM lane has three steps) and the tests it lists as unfinished.
report_hang() {
  local store hangs file stamp newest="" newest_stamp="" tests label matched
  store=${XCSLOT_HOME:+$XCSLOT_HOME/v1}
  hangs=${store:-$HOME/Library/Application Support/xcslot/v1}/hangs
  for file in "$hangs"/*.txt; do
    [[ -f "$file" ]] || continue
    [[ ${file##*/} == stall-* ]] && continue  # a stall snapshot (first time limit), not the kill's report
    stamp=${file%.txt}
    stamp=${stamp: -15}
    [[ "$stamp" < "$run_stamp" || "$stamp" < "$newest_stamp" ]] && continue
    matched=0
    for label in "$@"; do grep -qxF "label: $label" "$file" && matched=1; done
    [[ $matched -eq 1 ]] || continue
    newest=$file newest_stamp=$stamp
  done
  if [[ -z "$newest" ]]; then
    echo "test.sh: $1 hung (xcslot exit 124); no hang report in $hangs" >&2
    return 0
  fi
  echo "test.sh: $1 hung (xcslot exit 124); hang report: $newest" >&2
  # Placeholders (HangReport.outputSections): `  (none seen)`, `  (unknown: output not captured)`.
  tests=$(awk -v heading='== tests started, not finished (most recent first) ==' '
    $0 == heading { on = 1; next }
    on && ($0 == "  (none seen)" || $0 == "  (unknown: output not captured)") { next }
    on && /^  / { sub(/^  /, ""); out = out (out == "" ? "" : ", ") $0; next }
    on { exit }
    END { print out }' "$newest")
  [[ -n "$tests" ]] && echo "test.sh: tests started, not finished: $tests" >&2
  return 0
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
  if [[ "$lane_flag" == --ios ]]; then
    limit_for IOS
    only=PercolatorCompanionTests
  else
    limit_for UI_IOS
    only=PercolatorCompanionUITests
  fi
  # This worktree's own simulator (scripts/ios-simulator.sh), by UDID: a name can resolve to another runtime's device.
  udid=$("$root/scripts/ios-simulator.sh") || { echo "test.sh: no iOS simulator for this worktree" >&2; exit 1; }
  xcrun=${PERCOLATOR_XCRUN:-xcrun}
  sim_state() {
    "$xcrun" simctl list devices -j 2> /dev/null \
      | jq -r --arg u "$udid" '[.devices[][] | select(.udid == $u) | .state] | first // empty' 2> /dev/null || true
  }
  booted_before=0
  [[ "$(sim_state)" == Booted ]] && booted_before=1
  # The boot step leaves the simulator running: shut it down again, unless the caller chose it, it was booted before
  # this run (someone uses it), or another run is still testing on it.
  shutdown_simulator() {
    if [[ -z "${PERCOLATOR_IOS_SIMULATOR:-}" && $booted_before -eq 0 ]] \
      && ! "${PERCOLATOR_PGREP:-pgrep}" -f -- "id=$udid" > /dev/null 2>&1; then
      "$xcrun" simctl shutdown "$udid" > /dev/null 2>&1 || true
    fi
  }
  if [[ "$lane_flag" == --ui-ios ]]; then
    # The runner (in the simulator) can't start processes: each test asks percolator-ui-harness on this Mac for a
    # fresh percolatord over loopback (apps/ios/AGENTS.md). Its daemons live under this run's temp root (reaped on exit).
    core="$root/packages/PercolatorCore"
    bin=${PERCOLATOR_UI_HARNESS_BIN:-}
    if [[ -z "$bin" ]]; then
      for product in percolatord percolator-ui-harness; do
        rc=0
        "$root/scripts/xcslot" run --weight auto:1 --label "build $product" -- swift build --package-path "$core" --product "$product" || rc=$?
        [[ $rc -eq 0 ]] || { echo "test.sh: building $product failed" >&2; exit $rc; }
      done
      bin=$(swift build --package-path "$core" --show-bin-path)
    fi
  fi
  # #684: build and boot (CPU-heavy) under xcode tickets; the tests (mostly waiting on the simulator) under pool `tests`,
  # which holds no build budget but keeps the watchdog, hang reports and the simulator's device lease (`id=`).
  ios=(-project "$root/apps/ios/PercolatorCompanion.xcodeproj" -scheme PercolatorCompanion
    -destination "platform=iOS Simulator,id=$udid" -skipPackagePluginValidation)
  split_test_args "$@"
  rc=0
  "$root/scripts/xcslot" run --weight auto:1 --label "build $lane_flag" -- xcodebuild build-for-testing "${ios[@]}" \
    ${build_args[@]+"${build_args[@]}"} || rc=$?
  if [[ $rc -ne 0 ]]; then
    [[ $rc -eq 124 ]] && report_hang "build $lane_flag"
    echo "test.sh: building for testing failed (exit $rc)" >&2
    exit $rc
  fi
  "$root/scripts/xcslot" run --weight 1 --label "boot $lane_flag" -- "$xcrun" simctl bootstatus "$udid" -b >&2 || rc=$?
  if [[ $rc -ne 0 ]]; then
    [[ $rc -eq 124 ]] && report_hang "boot $lane_flag"
    echo "test.sh: booting simulator $udid failed (exit $rc)" >&2
    shutdown_simulator
    exit $rc
  fi
  if [[ "$lane_flag" == --ui-ios ]]; then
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
  run_tests "test $lane_flag" env ${limits[@]+"${limits[@]}"} "$root/scripts/xcslot" run --pool tests --label "test $lane_flag" -- \
    xcodebuild test-without-building "${ios[@]}" ${scope[@]+"${scope[@]}"} "$@"
  [[ $rc -eq 124 ]] && report_hang "test $lane_flag"
  stop_harness
  shutdown_simulator
  exit $rc
fi
if [[ $# -gt 0 && ( "$1" == "--mac" || "$1" == "--ui" ) ]]; then
  mode="$1"; shift
  if [[ "$mode" == "--ui" && -z "${PERCOLATOR_UI_IN_VM:-}" ]]; then
    ui_lane=${PERCOLATOR_UI:-auto}
    if [[ "$ui_lane" == local && -z "${PERCOLATOR_ALLOW_LOCAL:-}" ]]; then
      echo "test.sh: PERCOLATOR_UI=local takes over this Mac's screen; only the person decides that. Set PERCOLATOR_ALLOW_LOCAL=1 as well to run it (see apps/mac/UITests/AGENTS.md, run policy)." >&2
      exit 2
    fi
    tart=${TART:-tart}
    image=${PERCOLATOR_VM_IMAGE:-percolator-golden}
    vm=0
    if [[ "$ui_lane" == vm ]]; then
      vm=1
    elif [[ "$ui_lane" == auto && -z "${CI:-}" ]] && command -v "$tart" > /dev/null \
      && "$tart" list 2> /dev/null | awk -v image="$image" '$1 == "local" && $2 == image { found = 1 } END { exit !found }'; then
      vm=1
    elif [[ "$ui_lane" != local ]]; then
      echo "test.sh: no VM lane here (no tart or no '$image' image, or CI): running the UI tests on this Mac; they take over the screen." >&2
    fi
    if [[ $vm -eq 1 ]]; then
      # Validated (exit 2) before anything queues; no default here: test-vm.sh owns the VM lane's (3h inner cap).
      limit_for UI
      vm_limits=()
      [[ -n "$limit" ]] && vm_limits=("PERCOLATOR_VM_MAX_RUN=$limit")
      rc=0
      env ${vm_limits[@]+"${vm_limits[@]}"} "$root/scripts/test-vm.sh" "$@" || rc=$?
      [[ $rc -eq 124 ]] && report_hang "ui vm" "boot ui vm" "build ui vm"
      exit $rc
    fi
  fi
  mac=(-project "$root/apps/mac/Percolator.xcodeproj" -scheme Percolator -destination 'platform=macOS' -skipPackagePluginValidation)
  if [[ "$mode" == "--mac" ]]; then
    lane_flag=--mac
    refuse_release "$@"
    # xcodebuild unions every -only-testing, so the default target only applies when the caller scoped nothing.
    scope=(-only-testing:PercolatorMacTests)
    mac_label="test --mac"
    has_test_scope "$@" && scope=() && mac_label="test --mac (scoped)"
    limit_for MAC
    run_tests "$mac_label" env ${limits[@]+"${limits[@]}"} "$root/scripts/xcslot" run --weight auto:1 --label "$mac_label" -- \
      xcodebuild test "${mac[@]}" ${scope[@]+"${scope[@]}"} "$@"
    [[ $rc -eq 124 ]] && report_hang "$mac_label"
    exit $rc
  fi
  # Local UI lane (#684): build-for-testing under an xcode ticket, then the tests (mostly waiting: launches, animations,
  # accessibility queries) under pool `screen` (budget 1: one local UI run holds the screen at a time), holding no build
  # budget. The lane cap (the whole suite can pass xcslot's 60 min) is the test step's. By hand in a VM guest
  # (PERCOLATOR_UI_IN_VM) the same, unqueued there (XCSLOT_DISABLE=1).
  limit_for UI 3h
  split_test_args "$@"
  rc=0
  "$root/scripts/xcslot" run --weight auto:1 --label "build --ui" -- xcodebuild build-for-testing "${mac[@]}" \
    ${build_args[@]+"${build_args[@]}"} || rc=$?
  if [[ $rc -ne 0 ]]; then
    [[ $rc -eq 124 ]] && report_hang "build --ui"
    echo "test.sh: building for testing failed (exit $rc)" >&2
    exit $rc
  fi
  scope=(-only-testing:PercolatorMacUITests)
  has_test_scope "$@" && scope=()
  run_tests "test --ui" env ${limits[@]+"${limits[@]}"} "$root/scripts/xcslot" run --pool screen --label "test --ui" -- \
    xcodebuild test-without-building "${mac[@]}" ${scope[@]+"${scope[@]}"} "$@"
  [[ $rc -eq 124 ]] && report_hang "test --ui"
  exit $rc
fi
# The browser host's C++ unit tests (#322; helpers/browser-host, no CEF needed). Env-overridable for test-queue-wiring.sh.
browser_host_test=${PERCOLATOR_BROWSER_HOST_TEST:-$root/scripts/browser-host/test.sh}
run_browser_host() {
  echo "== BrowserHost"
  local rc=0
  limit_for BrowserHost
  env ${limits[@]+"${limits[@]}"} "$root/scripts/xcslot" run --weight auto:1 --label "test BrowserHost" -- "$browser_host_test" || rc=$?
  [[ $rc -eq 75 ]] && { echo "test.sh: queue full (xcslot exit 75), stopping" >&2; exit 75; }
  [[ $rc -eq 124 ]] && report_hang "test BrowserHost"
  return $rc
}
if [[ $# -gt 0 && ( "$1" == "BrowserHost" || "$1" == "--host" ) ]]; then
  shift
  [[ $# -eq 0 ]] || { echo "test.sh: the browser host tests take no arguments (got: $*)" >&2; exit 2; }
  run_browser_host
  exit $?
fi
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
# A run scoped by --filter/--skip is partial: one slot even for PercolatorCore, no iOS build. Other args (diff-coverage's
# build flags and scratch path, the verify step, #604) keep it whole.
scoped=0
# The caller's --scratch-path (diff-coverage's .build/coverage), else each package's .build: XCSLOT_BUILD_DIR below.
scratch_path="" previous=""
for argument in "$@"; do
  case "$argument" in --filter|--filter=*|--skip|--skip=*) scoped=1 ;; esac
  [[ "$previous" == --scratch-path ]] && scratch_path=$argument
  [[ "$argument" == --scratch-path=* ]] && scratch_path=${argument#--scratch-path=}
  previous=$argument
done
# An invalid cap refuses the whole run before anything is queued.
for package in "${packages[@]}"; do limit_for "$package"; done
[[ $host_tests -eq 1 ]] && limit_for BrowserHost
# 124 (a lane hung and was killed) wins over 1 (failures) in the final status.
status=0
for package in "${packages[@]}"; do
  # Tooling packages (ADR 0011: ProjectFormatCheck, the app projects' guard) live under tools/.
  dir="$root/packages/$package"
  [[ -d "$dir" ]] || dir="$root/tools/$package"
  [[ -d "$dir" ]] || continue
  echo "== $package"
  # One slot per package, so other jobs can interleave between packages.
  rc=0
  limit_for "$package"
  lane_flags=()
  [[ $scoped -eq 0 && " ${ios_packages[*]} " == *" $package "* ]] && lane_flags=(--ios)
  [[ $build_only -eq 1 ]] && lane_flags+=(--build-only)
  # Weight from run history (#687, `xcslot history` sugg column), 1 until there are enough runs. A scoped run has its own
  # label: its cost is nothing like a whole run's.
  label="test $package"
  [[ $scoped -eq 1 ]] && label="test $package (scoped)"
  [[ $build_only -eq 1 ]] && label="build $package"
  # One temp root per package run (tests' TempDir, fake executables): whatever the run leaves there, processes
  # included, is reaped once it ends however it ended (#462). Short: Unix socket paths under it stay < 104 bytes.
  test_root=$(mktemp -d /tmp/pt-XXXXXX)
  # The ticket runs a script, not a bare `swift test`: name its scratch path for xcslot's cold detection (#751).
  env PERCOLATOR_TEST_ROOT="$test_root" XCSLOT_BUILD_DIR="${scratch_path:-$dir/.build}" ${limits[@]+"${limits[@]}"} \
    "$root/scripts/xcslot" run --weight auto:1 \
    --label "$label" -- "$root/scripts/test-package.sh" ${lane_flags[@]+"${lane_flags[@]}"} "$dir" "$@" || rc=$?
  "$root/scripts/reap-test-root.sh" "$test_root"
  test_root=""
  if [[ $rc -eq 75 ]]; then
    echo "test.sh: queue full (xcslot exit 75), stopping" >&2
    exit 75
  elif [[ $rc -eq 124 ]]; then
    report_hang "$label"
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
