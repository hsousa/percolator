#!/usr/bin/env bash
# Tests that test.sh and build.sh queue through xcslot with the right weights and labels, with a fake `xcslot` on
# PATH (the shim prefers it) that logs its argv and execs the command after `--`. Run: scripts/tests/test-queue-wiring.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
test_sh="$here/../test.sh"
build_sh="$here/../build.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
mkdir -p "$work/bin"

# FAKE_RC75_LABEL: the label that gets "queue full" (exit 75) instead of running. FAKE_RC124_LABEL: the label that
# "hangs" (exit 124) after writing a hang report into $XCSLOT_HOME/v1/hangs (FAKE_REPORT = its unfinished-tests lines,
# "none" = no report). Every call logs `limit <label> <XCSLOT_MAX_RUN or unset>`.
cat > "$work/bin/xcslot" << 'STUB'
#!/usr/bin/env bash
echo "xcslot $*" >> "$STUB_LOG"
args=("$@")
label=""
for ((i = 0; i < ${#args[@]}; i++)); do
  [[ "${args[i]}" == --label ]] && label=${args[i + 1]}
  if [[ "${args[i]}" == -- ]]; then cmd=("${args[@]:i+1}"); break; fi
done
echo "limit $label ${XCSLOT_MAX_RUN-unset}" >> "$STUB_LOG"
echo "builddir $label ${XCSLOT_BUILD_DIR-unset}" >> "$STUB_LOG"
[[ -n "${FAKE_RC75_LABEL:-}" && "$label" == "$FAKE_RC75_LABEL" ]] && exit 75
if [[ -n "${FAKE_RC124_LABEL:-}" && "$label" == "$FAKE_RC124_LABEL" ]]; then
  if [[ "${FAKE_REPORT:-}" != none ]]; then
    mkdir -p "$XCSLOT_HOME/v1/hangs"
    report="$XCSLOT_HOME/v1/hangs/xcode-7-$$-$(date +%Y%m%d-%H%M%S).txt"
    printf 'xcslot hang report\nlabel: %s\n\n== tests started, not finished (most recent first) ==\n%b\n== suites started, not finished (most recent first) ==\n  Suite\n' "$label" \
      "${FAKE_REPORT:-  stuck()\\n  -[M.C testHang]\\n}" > "$report"
  fi
  exit 124
fi
exec "${cmd[@]}"
STUB
# swift fails for the package named in STUB_FAIL_PKG; `swift test` prints a Swift Testing summary (on stderr, as the
# real one) except for the package named in STUB_NO_SUMMARY_PKG (#825: a run that stops early with exit 0); xcodebuild
# exits STUB_XCODEBUILD_RC, or 65 for the scheme named in STUB_XCODEBUILD_FAIL_SCHEME, and logs its working directory.
cat > "$work/bin/swift" << 'STUB'
#!/usr/bin/env bash
echo "swift $*" >> "$STUB_LOG"
[[ -d "${PERCOLATOR_TEST_ROOT:-/nonexistent}" ]] && echo "swift-root $PERCOLATOR_TEST_ROOT" >> "$STUB_LOG"
echo "swift-width ${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH-unset}" >> "$STUB_LOG"
[[ -n "${STUB_FAIL_PKG:-}" && "$*" == *"/packages/$STUB_FAIL_PKG"* ]] && exit 1
if [[ "$1" == test ]]; then
  echo "◇ Test aTest() started."
  [[ -n "${STUB_NO_SUMMARY_PKG:-}" && "$*" == *"/$STUB_NO_SUMMARY_PKG"* ]] && exit 0
  echo "✔ Test run with 1 test in 1 suite passed after 0.001 seconds." >&2
fi
exit 0
STUB
# `-version` prints STUB_XCODE_VERSION (default 27.2); build-for-testing with -derivedDataPath D leaves an .xctestrun in
# D/Build/Products (the VM lane copies it) and exits STUB_BUILD_RC.
cat > "$work/bin/xcodebuild" << 'STUB'
#!/usr/bin/env bash
[[ "$1" == -version ]] && { printf 'Xcode %s\nBuild version X\n' "${STUB_XCODE_VERSION:-27.2}"; exit 0; }
echo "xcodebuild $*" >> "$STUB_LOG"
echo "xcodebuild-cwd $PWD" >> "$STUB_LOG"
if [[ "$1" == build-for-testing ]]; then
  args=("$@")
  for ((i = 0; i < ${#args[@]}; i++)); do
    [[ "${args[i]}" == -derivedDataPath ]] && { mkdir -p "${args[i + 1]}/Build/Products"; touch "${args[i + 1]}/Build/Products/Percolator_macosx27.2-arm64.xctestrun"; }
  done
  exit "${STUB_BUILD_RC:-0}"
fi
[[ -n "${TEST_RUNNER_PERCOLATOR_UI_HARNESS:-}" ]] && echo "xcodebuild-harness $TEST_RUNNER_PERCOLATOR_UI_HARNESS token=${TEST_RUNNER_PERCOLATOR_UI_HARNESS_TOKEN:-}" >> "$STUB_LOG"
[[ -n "${STUB_XCODEBUILD_FAIL_SCHEME:-}" && " $* " == *" -scheme $STUB_XCODEBUILD_FAIL_SCHEME "* ]] && exit 65
[[ -n "${STUB_XCODEBUILD_SAY:-}" ]] && echo "$STUB_XCODEBUILD_SAY"
exit "${STUB_XCODEBUILD_RC:-0}"
STUB
# Stands in for scripts/browser-host/test.sh (PERCOLATOR_BROWSER_HOST_TEST); exits STUB_HOST_RC.
printf '#!/usr/bin/env bash\necho "browser-host-test $*" >> "$STUB_LOG"\nexit "${STUB_HOST_RC:-0}"\n' > "$work/bin/browser-host-test"
# tart for the VM --ui lane (scripts/test-vm.sh): image present, boots at once, the guest run passes one test.
cat > "$work/bin/tart" << 'STUB'
#!/usr/bin/env bash
echo "tart $*" >> "$STUB_LOG"
case "$1" in
  list) echo "local  percolator-golden  140 GB 85 GB 1 minute ago stopped" ;;
  run) exec sleep 30 ;;
  exec) shift; [[ "$1" == -i ]] && { cat > /dev/null; shift; }
    [[ "$2" == xcodebuild ]] && printf 'Xcode %s\nBuild version X\n' "${STUB_GUEST_XCODE_VERSION:-27.2}"
    [[ "$2" == bash ]] && echo "Executed 1 tests, with 0 failures" ;;
esac
exit 0
STUB
# The --ios lane's simulator (scripts/ios-simulator.sh + test.sh's state/shutdown): `sim-xcrun` lists $STUB_SIM_DEVICES
# (default: none); `sim-xcslot sim ensure` prints SIM-9 when $STUB_SIM_DEVICES is set, else fails like xcslot with no
# device type; `sim-pgrep` exits STUB_PGREP_RC (1 = no other run). jq is the real one.
cat > "$work/bin/sim-xcrun" << 'STUB'
#!/usr/bin/env bash
echo "sim-xcrun $*" >> "$STUB_LOG"
case "$2 $3" in
  "list devices") devices=${STUB_SIM_DEVICES:-}; [[ -n "$devices" ]] || devices='{"devices":{}}'; echo "$devices" ;;
esac
exit 0
STUB
# xcrun for runs that don't use sim-xcrun: no devices; `simctl bootstatus` exits STUB_BOOT_RC.
cat > "$work/bin/xcrun" << 'STUB'
#!/usr/bin/env bash
echo "xcrun $*" >> "$STUB_LOG"
case "$2 $3" in
  "list devices") echo '{"devices":{}}' ;;
esac
[[ "$2" == bootstatus ]] && exit "${STUB_BOOT_RC:-0}"
exit 0
STUB
cat > "$work/bin/sim-xcslot" << 'STUB'
#!/usr/bin/env bash
echo "sim-xcslot $*" >> "$STUB_LOG"
[[ "$1 $2" == "sim ensure" ]] || exit 0
[[ -n "${STUB_SIM_DEVICES:-}" ]] && { echo SIM-9; exit 0; }
echo "xcslot: no simulator device type named 'iPhone 17'" >&2
exit 1
STUB
printf '#!/usr/bin/env bash\necho "sim-pgrep $*" >> "$STUB_LOG"\nexit "${STUB_PGREP_RC:-1}"\n' > "$work/bin/sim-pgrep"
# --ui-ios's fixture harness (PERCOLATOR_UI_HARNESS_BIN=$work/hbin): logs its argv, writes port 4242 (not with
# STUB_HARNESS_SILENT; exits 1 at once with STUB_HARNESS_DIES), logs "harness stopped" on SIGTERM.
mkdir -p "$work/hbin"
cat > "$work/hbin/percolator-ui-harness" << 'STUB'
#!/usr/bin/env bash
echo "harness $*" >> "$STUB_LOG"
echo "harness-groups $(ps -o pgid= -p $$ | tr -d ' ') $(ps -o pgid= -p $PPID | tr -d ' ')" >> "$STUB_LOG"
[[ -n "${STUB_HARNESS_DIES:-}" ]] && exit 1
while [[ $# -gt 0 ]]; do [[ "$1" == --port-file ]] && port_file=$2; shift; done
trap 'echo "harness stopped" >> "$STUB_LOG"; rm -f "$port_file"; exit 0' TERM
[[ -n "${STUB_HARNESS_SILENT:-}" ]] || echo "4242 t0ken" > "$port_file"
while true; do sleep 0.1; done
STUB
chmod +x "$work/bin/"* "$work/hbin/"*
ln -s "$(command -v jq)" "$work/bin/jq"

run() { # run <env assignments...> <script> [args]; sets $status, log in $work/log, output in $work/out
  : > "$work/log"
  env -u CI -u PERCOLATOR_UI_IN_VM -u XCSLOT_MAX_RUN -u PERCOLATOR_TEST_MAX_RUN -u PERCOLATOR_TEST_MAX_RUN_PERCOLATORCORE \
    -u PERCOLATOR_TEST_MAX_RUN_PERCOLATORSLOTS -u PERCOLATOR_TEST_MAX_RUN_PERCOLATORUI -u PERCOLATOR_TEST_MAX_RUN_PERCOLATORPROTOCOL \
    -u PERCOLATOR_TEST_MAX_RUN_PERCOLATORCLIENT -u PERCOLATOR_TEST_MAX_RUN_BROWSERHOST -u PERCOLATOR_TEST_MAX_RUN_MAC \
    -u PERCOLATOR_TEST_MAX_RUN_UI -u PERCOLATOR_TEST_MAX_RUN_IOS -u PERCOLATOR_TEST_MAX_RUN_UI_IOS -u PERCOLATOR_UI_HARNESS_BIN \
    -u PERCOLATOR_UI_HARNESS_WAIT -u TEST_RUNNER_PERCOLATOR_UI_HARNESS -u TEST_RUNNER_PERCOLATOR_UI_HARNESS_TOKEN -u PERCOLATOR_IOS_SIMULATOR -u PERCOLATOR_UI -u PERCOLATOR_VM_MAX_RUN -u XCSLOT_MAX_WAIT -u XCSLOT_HELD -u XCSLOT_JOBS \
    -u PERCOLATOR_VM_QUEUED -u PERCOLATOR_VM_DERIVED -u PERCOLATOR_XCRUN -u SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH PATH="$work/bin:/usr/bin:/bin" STUB_LOG="$work/log" XCSLOT_HOME="$work/home" \
    TART="$work/bin/tart" PERCOLATOR_VM_RESULTS="$work/results" PERCOLATOR_VM_DERIVED="$work/derived" PERCOLATOR_VM_POLL=0.1 PERCOLATOR_VM_BOOT_TIMEOUT=5 \
    PERCOLATOR_BROWSER_HOST_TEST="$work/bin/browser-host-test" "$@" > "$work/out" 2>&1
  status=$?
}

check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out"; fi
}
logged() { grep -q -- "$1" "$work/log"; }

root=$(cd -- "$here/../.." &> /dev/null && pwd)

run env "$test_sh"
check "all packages: exits 0" $((status == 0 ? 0 : 1))
lane="$root/scripts/test-package.sh"
for pkg in PercolatorSlots PercolatorCore; do
  logged "^xcslot run --weight auto:1 --label test $pkg -- $lane $root/packages/$pkg\$" && logged "^swift test --package-path $root/packages/$pkg\$"
  check "package lane queues $pkg (history weight, fallback 1, label 'test $pkg', no iOS build)" $?
  ! logged "-scheme $pkg "; check "$pkg: no iOS build" $?
done
# ADR 0011: the app projects' guard is a tooling package under tools/, queued like the others and before BrowserHost.
logged "^xcslot run --weight auto:1 --label test ProjectFormatCheck -- $lane $root/tools/ProjectFormatCheck\$" &&
  logged "^swift test --package-path $root/tools/ProjectFormatCheck\$"
check "package lane queues tools/ProjectFormatCheck (auto:1, label 'test ProjectFormatCheck', no iOS build)" $?
! logged "-scheme ProjectFormatCheck "; check "ProjectFormatCheck: no iOS build" $?
# #462: each package run gets its own /tmp/pt-XXXXXX temp root, reaped (removed) once the run ends.
roots=$(grep '^swift-root ' "$work/log" | cut -d' ' -f2 | sort -u)
[[ $(echo "$roots" | grep -c '^/tmp/pt-[A-Za-z0-9]\{6\}$') -eq $(grep -c '^swift test ' "$work/log") ]]
check "every package run sees its own PERCOLATOR_TEST_ROOT" $?
leftover=0; for dir in $roots; do [[ -e "$dir" ]] && leftover=1; done
check "every run's temp root is removed after it" $leftover
# #588: Swift Testing starts every test at once and a test's time limit counts its wait for a cooperative thread, so a
# whole Core run failed ~1500 tests on time; every package run caps the tests in flight (64 unless the caller set it).
[[ $(grep -c '^swift-width 64$' "$work/log") -eq $(grep -c '^swift test ' "$work/log") ]]
check "every package run caps Swift Testing's parallelism at 64" $?
# ADR 0002: Protocol, Client and UI also build for iOS, inside the package's own ticket, right after its swift test.
# #815: its DerivedData is inside the lane's scratch path (the folder the ticket claims), not Xcode's shared one.
ios_build() {
  echo "^xcodebuild build -quiet -scheme $1 -destination generic/platform=iOS -skipPackagePluginValidation -derivedDataPath $root/packages/$1/.build/ios-derived-data\$"
}
for pkg in PercolatorProtocol PercolatorClient PercolatorUI; do
  logged "^xcslot run --weight auto:1 --label test $pkg -- $lane --ios $root/packages/$pkg\$" && logged "^swift test --package-path $root/packages/$pkg\$"
  check "package lane queues $pkg with its iOS build (auto:1, label 'test $pkg')" $?
  logged "$(ios_build "$pkg")"; check "$pkg: builds for generic/platform=iOS" $?
  swift_line=$(grep -n -m1 "^swift test --package-path $root/packages/$pkg\$" "$work/log" | cut -d: -f1)
  ios_line=$(grep -n -m1 -e "$(ios_build "$pkg")" "$work/log" | cut -d: -f1)
  next_ticket=$(awk -v from="$swift_line" 'NR > from && /^xcslot / { print NR; exit }' "$work/log")
  [[ -n "$ios_line" && $ios_line -gt $swift_line && ( -z "$next_ticket" || $ios_line -lt $next_ticket ) ]]
  check "$pkg: the iOS build runs after its swift test, in the same ticket" $?
  [[ $(sed -n "$((ios_line + 1))p" "$work/log") == "xcodebuild-cwd $root/packages/$pkg" ]]; check "$pkg: the iOS build runs in the package dir" $?
done


logged "^xcslot run --weight auto:1 --label test BrowserHost -- $work/bin/browser-host-test\$" && logged '^browser-host-test $'
check "all packages: the browser host tests queue too (auto:1, label 'test BrowserHost')" $?
in_order() { [[ $(grep -n -m1 -e "$1" "$work/log" | cut -d: -f1) -lt $(grep -n -m1 -e "$2" "$work/log" | cut -d: -f1) ]]; }
in_order 'label test ProjectFormatCheck' 'label test BrowserHost'; check "all packages: the browser host tests run last" $?
run env SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 "$test_sh" PercolatorCore
logged '^swift-width 8$' && ! logged '^swift-width 64$'
check "a caller's SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH wins" $?
# #682: the ticket's XCSLOT_JOBS reaches swift test (before the caller's args, so a caller's -j wins) and the iOS build.
run env XCSLOT_JOBS=5 "$test_sh" PercolatorClient --scratch-path s
logged "^swift test --package-path $root/packages/PercolatorClient -j 5 --scratch-path s\$" \
  && logged "^xcodebuild build -quiet -scheme PercolatorClient -destination generic/platform=iOS -skipPackagePluginValidation -derivedDataPath /.*/s/ios-derived-data -jobs 5\$"
check "a package lane passes the ticket's XCSLOT_JOBS to swift test and the iOS build" $?
run env XCSLOT_JOBS=lots "$test_sh" PercolatorSlots
logged "^swift test --package-path $root/packages/PercolatorSlots\$"; check "an unusable XCSLOT_JOBS adds no flag" $?
# #751: a package lane's ticket wraps test-package.sh, so it names the scratch path for xcslot's cold detection.
run env "$test_sh"
logged "^builddir test PercolatorCore $root/packages/PercolatorCore/.build\$" \
  && logged "^builddir test ProjectFormatCheck $root/tools/ProjectFormatCheck/.build\$" && logged '^builddir test BrowserHost unset$'
check "package lanes pass XCSLOT_BUILD_DIR = <pkg>/.build (BrowserHost none)" $?
run env "$test_sh" PercolatorUI --scratch-path s -Xswiftc -g
logged '^builddir test PercolatorUI s$'; check "a package lane's --scratch-path is its XCSLOT_BUILD_DIR" $?
run env "$test_sh" PercolatorUI --filter X --scratch-path=/cov
logged '^builddir test PercolatorUI (scoped) /cov$'; check "a package lane's --scratch-path=… is its XCSLOT_BUILD_DIR" $?
run env XCSLOT_BUILD_DIR=/inherited "$test_sh" --mac
logged '^builddir test --mac unset$'; check "bare xcodebuild lanes pass no XCSLOT_BUILD_DIR (xcslot reads the command), an inherited one dropped" $?

run env STUB_XCODEBUILD_FAIL_SCHEME=PercolatorClient "$test_sh"
check "a failing iOS build makes the run exit 1" $((status == 1 ? 0 : 1))
grep -q 'PercolatorClient does not build for iOS (xcodebuild exit 65)' "$work/out"; check "a failing iOS build names the package" $?
[[ $(grep -c '^swift ' "$work/log") == 6 ]] && logged "$(ios_build PercolatorUI)"; check "a failing iOS build does not stop the others" $?
run env STUB_FAIL_PKG=PercolatorUI "$test_sh" PercolatorUI
check "failing tests with a passing iOS build exit 1" $((status == 1 ? 0 : 1))
logged "$(ios_build PercolatorUI)"; check "failing tests still run the iOS build" $?
# #825: `swift test` exited 0 after the test process stopped mid-run; without Swift Testing's summary the lane fails.
run env STUB_NO_SUMMARY_PKG=PercolatorUI "$test_sh" PercolatorUI
check "a run with no Swift Testing summary exits 1" $((status == 1 ? 0 : 1))
grep -q 'PercolatorUI: swift test exited 0 without a Swift Testing summary' "$work/out"
check "a run with no summary says so" $?
logged "$(ios_build PercolatorUI)"; check "a run with no summary still runs the iOS build" $?
run env STUB_NO_SUMMARY_PKG=PercolatorSlots "$test_sh" PercolatorSlots
check "a run with no summary fails a lane without an iOS build too" $((status == 1 ? 0 : 1))
run env "$test_sh" PercolatorSlots
grep -q 'Test run with 1 test in 1 suite passed' "$work/out" && grep -q 'Test aTest() started' "$work/out"
check "swift test's output (stdout and stderr) still reaches the caller" $?
run env STUB_NO_SUMMARY_PKG=PercolatorUI "$test_sh" PercolatorUI --build
check "a build-only lane needs no summary" $((status == 0 ? 0 : 1))
run env "$test_sh" PercolatorClient
check "one iOS package: exits 0" $((status == 0 ? 0 : 1))
logged "$(ios_build PercolatorClient)"; check "one iOS package: builds for iOS too" $?
run env STUB_XCODEBUILD_FAIL_SCHEME=PercolatorProtocol "$test_sh" PercolatorProtocol
check "one iOS package: a failing iOS build exits 1" $((status == 1 ? 0 : 1))
# Weights come from run history (#687), so a scoped (--filter/--skip) run gets its own label; other args (diff-coverage's
# -Xswiftc) keep it whole.
run env "$test_sh" PercolatorCore -Xswiftc -profile-generate
logged "^xcslot run --weight auto:1 --label test PercolatorCore -- $lane $root/packages/PercolatorCore -Xswiftc -profile-generate\$"
check "a whole PercolatorCore run with build flags keeps the whole-run label" $?
for scope in --filter --skip; do
  run env "$test_sh" PercolatorCore "$scope" Config
  logged "^xcslot run --weight auto:1 --label test PercolatorCore (scoped) -- $lane $root/packages/PercolatorCore $scope Config\$"
  check "a PercolatorCore run scoped by $scope gets the scoped label" $?
done
run env "$test_sh" PercolatorCore --filter=Config
logged "^xcslot run --weight auto:1 --label test PercolatorCore (scoped) -- $lane $root/packages/PercolatorCore --filter=Config\$"
check "a PercolatorCore run scoped by --filter=… gets the scoped label" $?
run env "$test_sh" PercolatorUI --filter Composer
! logged '^xcodebuild'; check "extra args (a filtered run) skip the iOS build" $?
run env "$test_sh" PercolatorUI --skip=Composer
! logged '^xcodebuild'; check "a run scoped by --skip=… skips the iOS build" $?
# diff-coverage.sh is the verify step (#604): its unscoped run (build flags, own scratch path) keeps the iOS build.
run env "$test_sh" PercolatorUI --scratch-path /tmp/cov -Xswiftc -profile-generate
logged "^xcslot run --weight auto:1 --label test PercolatorUI -- $lane --ios $root/packages/PercolatorUI --scratch-path /tmp/cov -Xswiftc -profile-generate\$" \
  && logged "^xcodebuild build -quiet -scheme PercolatorUI -destination generic/platform=iOS -skipPackagePluginValidation -derivedDataPath /tmp/cov/ios-derived-data\$"
check "build flags without --filter/--skip keep the iOS build, its DerivedData in the caller's scratch path" $?
# #753: `--build` = the build-only verify lane (`build:PercolatorUI`): sources and tests built, iOS too, nothing run.
run env XCSLOT_JOBS=3 "$test_sh" PercolatorUI --build
check "--build: exits 0" $((status == 0 ? 0 : 1))
logged "^xcslot run --weight auto:1 --label build PercolatorUI -- $lane --ios --build-only $root/packages/PercolatorUI\$" \
  && logged "^swift build --package-path $root/packages/PercolatorUI --build-tests -j 3\$" && ! logged '^swift test'
check "--build: one ticket (auto:1, label 'build PercolatorUI') builds sources + tests, runs no tests" $?
logged "^xcodebuild build -quiet -scheme PercolatorUI -destination generic/platform=iOS -skipPackagePluginValidation -derivedDataPath $root/packages/PercolatorUI/.build/ios-derived-data -jobs 3\$"
check "--build: the iOS build still runs" $?
run env "$test_sh" PercolatorCore --build
logged "^xcslot run --weight auto:1 --label build PercolatorCore -- $lane --build-only $root/packages/PercolatorCore\$" && ! logged '^xcodebuild'
check "--build of a macOS-only package: no iOS build" $?
run env STUB_FAIL_PKG=PercolatorUI "$test_sh" PercolatorUI --build
check "--build: a failing build exits 1" $((status == 1 ? 0 : 1))
run env STUB_XCODEBUILD_FAIL_SCHEME=PercolatorUI "$test_sh" PercolatorUI --build
check "--build: a failing iOS build exits 1" $((status == 1 ? 0 : 1))
for args in "PercolatorUI --build --filter X" "PercolatorUI --build --skip=X" "--build" "PercolatorUI --build -Xswiftc -profile-generate"; do
  run env "$test_sh" $args
  [[ $status -eq 2 ]] && ! logged '^xcslot'; check "--build refuses '$args' (exit 2, nothing queued)" $?
done

run env STUB_HOST_RC=1 "$test_sh"
check "failing browser host tests make the run exit 1" $((status == 1 ? 0 : 1))
[[ $(grep -c '^swift ' "$work/log") == 6 ]]; check "failing browser host tests still run every package" $?

run env "$test_sh" BrowserHost
check "BrowserHost: exits 0" $((status == 0 ? 0 : 1))
[[ $(grep -c '^xcslot' "$work/log") == 1 ]] && logged 'label test BrowserHost'; check "BrowserHost: queues only the browser host tests" $?
run env "$test_sh" --host
[[ $(grep -c '^xcslot' "$work/log") == 1 ]] && logged 'label test BrowserHost'; check "--host: queues only the browser host tests" $?
run env STUB_HOST_RC=3 "$test_sh" --host
check "--host: a failure exits nonzero" $((status != 0 ? 0 : 1))
run env "$test_sh" --host --filter x
check "--host: extra args are refused" $((status == 2 ? 0 : 1))
! logged '^xcslot'; check "--host: refused args queue nothing" $?
run env FAKE_RC75_LABEL="test BrowserHost" "$test_sh"
check "browser host queue full (75) exits 75" $((status == 75 ? 0 : 1))

run env "$test_sh" PercolatorCore --filter Config
logged "^xcslot run --weight auto:1 --label test PercolatorCore (scoped) -- $lane $root/packages/PercolatorCore --filter Config\$" \
  && logged "^swift test --package-path $root/packages/PercolatorCore --filter Config\$"
check "one package: extra args reach swift test" $?
[[ $(grep -c '^xcslot' "$work/log") == 1 ]]; check "one package: queues exactly once" $?
run env "$test_sh" --filter Config
! logged 'BrowserHost'; check "all packages with extra args: no browser host tests" $?

# SwiftPM's own coverage JSON export (PercolatorUI: >5 GB in 3 s, unbounded) must never run (#411).
run env "$test_sh" PercolatorUI --enable-code-coverage
check "--enable-code-coverage is refused (exit 2)" $((status == 2 ? 0 : 1))
! logged '^xcslot'; check "--enable-code-coverage queues nothing" $?
grep -q 'diff-coverage.sh' "$work/out"; check "--enable-code-coverage points to diff-coverage.sh" $?
run env "$test_sh" --filter X --enable-code-coverage
check "--enable-code-coverage is refused for all packages too" $((status == 2 ? 0 : 1))

run env STUB_FAIL_PKG=PercolatorCore "$test_sh"
check "a failing package makes the run exit 1" $((status == 1 ? 0 : 1))
[[ $(grep -c '^swift ' "$work/log") == 6 ]]; check "a failing package does not stop the others" $?

run env FAKE_RC75_LABEL="test PercolatorSlots" "$test_sh"
check "queue full (75) exits 75" $((status == 75 ? 0 : 1))
grep -q 'queue full (xcslot exit 75), stopping' "$work/out"; check "queue full says so" $?
! logged 'PercolatorCore' && ! logged 'PercolatorClient'; check "queue full does not run the next packages" $?

run env "$test_sh" --mac
logged '^xcslot run --weight auto:1 --label test --mac -- xcodebuild test'; check "--mac: auto:1, label 'test --mac'" $?
# #687: a scoped run's cost differs, so it has its own history key.
run env "$test_sh" --mac -only-testing:PercolatorMacTests/X
logged '^xcslot run --weight auto:1 --label test --mac (scoped) -- xcodebuild test'; check "--mac -only-testing: label 'test --mac (scoped)'" $?

run env STUB_XCODEBUILD_RC=7 "$test_sh" --mac
check "--mac: the exit status passes through" $((status == 7 ? 0 : 1))
# #882: xcodebuild relaunches a crashed test host and reports only the last launch, so a "passing" run with a relaunch
# fails the lane; a failing one keeps its own status.
restart='Restarting after unexpected exit, crash, or test timeout in NewSessionHintsTests/a(); summary will include totals from previous launches.'
run env STUB_XCODEBUILD_SAY="$restart" "$test_sh" --mac
check "--mac: a relaunched test host fails the lane (exit 1)" $((status == 1 ? 0 : 1))
grep -q '^error: test.sh: test --mac: the test host crashed and was relaunched' "$work/out" && grep -qF "$restart" "$work/out"
check "--mac: a relaunch says so; xcodebuild's output still shows" $?
run env STUB_XCODEBUILD_SAY="$restart" STUB_XCODEBUILD_RC=65 "$test_sh" --mac
check "--mac: a failed run with a relaunch keeps its status" $((status == 65 ? 0 : 1))
run env STUB_XCODEBUILD_SAY="Test Suite 'All tests' passed" "$test_sh" --mac
check "--mac: other output passes" $((status == 0 ? 0 : 1))

# #684 (scripts/test-args.sh splits the caller's args): the UI and iOS lanes build under an xcode ticket, then run the
# tests without one (local --ui: pool screen = one local UI run at a time; iOS: pool tests).
mac_project="-project $root/apps/mac/Percolator.xcodeproj -scheme Percolator -destination platform=macOS -skipPackagePluginValidation"
run env PERCOLATOR_UI=local PERCOLATOR_ALLOW_LOCAL=1 "$test_sh" --ui
check "local --ui: exits 0" $((status == 0 ? 0 : 1))
logged "^xcslot run --weight auto:1 --label build --ui -- xcodebuild build-for-testing $mac_project\$"
check "local --ui: build-for-testing under an xcode ticket (auto:1, label 'build --ui')" $?
logged "^xcslot run --pool screen --label test --ui -- xcodebuild test-without-building $mac_project -only-testing:PercolatorMacUITests\$"
check "local --ui: test-without-building under the screen pool, no xcode ticket (label 'test --ui')" $?
in_order 'label build --ui' 'label test --ui'; check "local --ui: build before test" $?
run env PERCOLATOR_UI=local PERCOLATOR_ALLOW_LOCAL=1 "$test_sh" --ui -only-testing:PercolatorMacUITests/A -derivedDataPath /dd \
  -resultBundlePath /r.xcresult -test-iterations 2 -retry-tests-on-failure FOO=1
logged "^xcodebuild build-for-testing $mac_project -derivedDataPath /dd FOO=1\$"
check "local --ui: the build step gets the caller's build args, no test-only ones" $?
logged "^xcodebuild test-without-building $mac_project -only-testing:PercolatorMacUITests/A -derivedDataPath /dd -resultBundlePath /r.xcresult -test-iterations 2 -retry-tests-on-failure FOO=1\$"
check "local --ui: the test step gets every caller arg in order; a caller's -only-testing replaces the default" $?
run env PERCOLATOR_UI=local PERCOLATOR_ALLOW_LOCAL=1 STUB_BUILD_RC=65 "$test_sh" --ui
check "local --ui: a failed build exits with its status" $((status == 65 ? 0 : 1))
! logged 'label test --ui'; check "local --ui: a failed build runs no tests" $?
run env PERCOLATOR_UI=local PERCOLATOR_ALLOW_LOCAL=1 STUB_XCODEBUILD_RC=3 "$test_sh" --ui
check "local --ui: the test step's status passes through" $((status == 3 ? 0 : 1))
run env PERCOLATOR_UI=local PERCOLATOR_ALLOW_LOCAL=1 STUB_XCODEBUILD_SAY="$restart" "$test_sh" --ui
check "local --ui: a relaunched test host fails the lane (exit 1)" $((status == 1 ? 0 : 1))

# Run cap per lane: PERCOLATOR_TEST_MAX_RUN_<LANE> > PERCOLATOR_TEST_MAX_RUN > lane default > unset (xcslot's own).
run env "$test_sh"
[[ $(grep -c '^limit .* unset$' "$work/log") == 7 ]]; check "caps unset: no XCSLOT_MAX_RUN for any lane" $?
run env XCSLOT_MAX_RUN=7m "$test_sh" PercolatorCore
logged '^limit test PercolatorCore 7m$'; check "caps unset: an inherited XCSLOT_MAX_RUN passes through" $?
run env PERCOLATOR_TEST_MAX_RUN=20m "$test_sh"
[[ $(grep -c '^limit .* 20m$' "$work/log") == 7 ]]; check "global cap applies to every package and the browser host" $?
run env PERCOLATOR_TEST_MAX_RUN=20m PERCOLATOR_TEST_MAX_RUN_PERCOLATORCORE=90m PERCOLATOR_TEST_MAX_RUN_BROWSERHOST=2h "$test_sh"
logged '^limit test PercolatorCore 90m$' && logged '^limit test PercolatorSlots 20m$' && logged '^limit test BrowserHost 2h$'
check "per-package cap wins over the global one, others keep the global" $?
run env PERCOLATOR_TEST_MAX_RUN_PERCOLATORSLOTS=0 "$test_sh" PercolatorSlots
logged '^limit test PercolatorSlots 0$'; check "cap 0 (off) passes through" $?
run env XCSLOT_MAX_RUN=7m PERCOLATOR_TEST_MAX_RUN=45s "$test_sh" PercolatorSlots
logged '^limit test PercolatorSlots 45s$'; check "cap overrides an inherited XCSLOT_MAX_RUN" $?
run env PERCOLATOR_TEST_MAX_RUN_BROWSERHOST=5m "$test_sh" --host
logged '^limit test BrowserHost 5m$'; check "--host: per-lane cap" $?
run env "$test_sh" --mac
logged '^limit test --mac unset$'; check "--mac: no cap by default" $?
run env PERCOLATOR_TEST_MAX_RUN=1h PERCOLATOR_TEST_MAX_RUN_MAC=2h "$test_sh" --mac
logged '^limit test --mac 2h$'; check "--mac: PERCOLATOR_TEST_MAX_RUN_MAC wins" $?
run env PERCOLATOR_UI=local PERCOLATOR_ALLOW_LOCAL=1 "$test_sh" --ui
logged '^limit test --ui 3h$'; check "local --ui: lane default 3h" $?
logged '^limit build --ui unset$'; check "local --ui: the lane cap is the test step's; the build keeps xcslot's" $?
run env PERCOLATOR_UI=local PERCOLATOR_ALLOW_LOCAL=1 PERCOLATOR_TEST_MAX_RUN=1h "$test_sh" --ui
logged '^limit test --ui 1h$'; check "local --ui: global cap over the lane default" $?
run env PERCOLATOR_UI=local PERCOLATOR_ALLOW_LOCAL=1 PERCOLATOR_TEST_MAX_RUN=1h PERCOLATOR_TEST_MAX_RUN_UI=4h "$test_sh" --ui
logged '^limit test --ui 4h$'; check "local --ui: PERCOLATOR_TEST_MAX_RUN_UI wins" $?
# VM --ui lane: the UI cap goes to test-vm.sh's test step (pool tests); the vm ticket = XCSLOT_MAX_WAIT (1 h) + that
# cap + 15 min (boot wait and boot, copy-in, collection).
run env PERCOLATOR_UI=vm "$test_sh" --ui
check "vm --ui: exits 0" $((status == 0 ? 0 : 1))
logged '^xcslot run --pool tests --weight 1 --label ui vm -- ' && logged '^limit ui vm 15300s$' && logged '^limit ui vm 3h$'
check "vm --ui: default caps vm ticket 4h15m, test step 3h" $?
run env PERCOLATOR_UI=vm PERCOLATOR_TEST_MAX_RUN=2h PERCOLATOR_TEST_MAX_RUN_UI=1h "$test_sh" --ui
logged '^limit ui vm 8100s$' && logged '^limit ui vm 1h$'; check "vm --ui: PERCOLATOR_TEST_MAX_RUN_UI sets the test step's cap, the vm ticket's follows" $?
run env PERCOLATOR_UI=vm PERCOLATOR_TEST_MAX_RUN=2h XCSLOT_MAX_WAIT=60 "$test_sh" --ui
logged '^limit ui vm 8160s$' && logged '^limit ui vm 2h$'; check "vm --ui: global cap; the vm ticket's cap follows XCSLOT_MAX_WAIT" $?
run env PERCOLATOR_UI=vm PERCOLATOR_TEST_MAX_RUN_UI=0 "$test_sh" --ui
logged '^limit ui vm 0s$' && logged '^limit ui vm 0$'; check "vm --ui: cap 0 turns both tickets' caps off" $?
run env PERCOLATOR_UI=vm PERCOLATOR_TEST_MAX_RUN_UI=3x "$test_sh" --ui
check "vm --ui: invalid cap exits 2" $((status == 2 ? 0 : 1))
! logged '^xcslot' && ! logged '^tart clone' && grep -q "PERCOLATOR_TEST_MAX_RUN_UI='3x' is not a duration" "$work/out"
check "vm --ui: invalid cap queues and clones nothing" $?
run env PERCOLATOR_TEST_MAX_RUN_PERCOLATORUI=abc "$test_sh"
check "invalid per-package cap exits 2" $((status == 2 ? 0 : 1))
! logged '^xcslot' && grep -q "PERCOLATOR_TEST_MAX_RUN_PERCOLATORUI='abc' is not a duration" "$work/out"
check "invalid cap queues nothing and names the variable" $?
run env PERCOLATOR_TEST_MAX_RUN=10x "$test_sh" PercolatorCore
check "invalid global cap exits 2" $((status == 2 ? 0 : 1))
run env PERCOLATOR_TEST_MAX_RUN=10x PERCOLATOR_TEST_MAX_RUN_PERCOLATORCORE=5m "$test_sh" PercolatorCore
check "a valid per-package cap shadows an invalid global one" $((status == 0 ? 0 : 1))
run env PERCOLATOR_TEST_MAX_RUN_MAC=-1 "$test_sh" --mac
check "--mac: invalid cap exits 2" $((status == 2 ? 0 : 1))

# Exit 124 (hung, killed): the run's hang report and its unfinished tests are named; the other lanes still run.
mkdir -p "$work/home/v1/hangs"
stale="$work/home/v1/hangs/xcode-1-1-20000101-000000.txt"
printf '== tests started, not finished (most recent first) ==\n  stale()\n\n' > "$stale"
run env FAKE_RC124_LABEL="test PercolatorSlots" "$test_sh"
check "hung package (124) exits 124" $((status == 124 ? 0 : 1))
logged 'label test PercolatorCore' && logged 'label test BrowserHost'; check "hung package does not stop the others" $?
grep -q "^test.sh: test PercolatorSlots hung (xcslot exit 124); hang report: $work/home/v1/hangs/xcode-7-" "$work/out"
check "124 names this run's hang report" $?
grep -qx 'test.sh: tests started, not finished: stuck(), -\[M.C testHang\]' "$work/out" && ! grep -q 'stale' "$work/out"
check "124 lists the unfinished tests, not an older report's" $?
run env FAKE_RC124_LABEL="test PercolatorSlots" STUB_FAIL_PKG=PercolatorCore "$test_sh"
check "124 wins over a failing package" $((status == 124 ? 0 : 1))
rm -f "$work/home/v1/hangs/"xcode-7-*
run env FAKE_RC124_LABEL="test PercolatorCore" FAKE_REPORT='  (none seen)\n' "$test_sh" PercolatorCore
grep -q 'hang report: ' "$work/out" && ! grep -q 'tests started, not finished' "$work/out"
check "124 with no unfinished tests: pointer only" $?
rm -f "$work/home/v1/hangs/"xcode-7-*
run env FAKE_RC124_LABEL="test PercolatorCore" FAKE_REPORT=none "$test_sh" PercolatorCore
check "124 without a report still exits 124" $((status == 124 ? 0 : 1))
grep -q "test.sh: test PercolatorCore hung (xcslot exit 124); no hang report in $work/home/v1/hangs" "$work/out"
check "124 without a report says so (the stale one is not ours)" $?
run env FAKE_RC124_LABEL="test BrowserHost" "$test_sh" --host
check "--host: 124 passes through" $((status == 124 ? 0 : 1))
grep -q 'test BrowserHost hung (xcslot exit 124); hang report: ' "$work/out"; check "--host: 124 names the report" $?
rm -f "$work/home/v1/hangs/"xcode-7-*
run env FAKE_RC124_LABEL="test --mac" "$test_sh" --mac
check "--mac: 124 passes through" $((status == 124 ? 0 : 1))
grep -q 'test --mac hung (xcslot exit 124); hang report: ' "$work/out"; check "--mac: 124 names the report" $?
rm -f "$work/home/v1/hangs/"xcode-7-*
run env PERCOLATOR_UI=vm FAKE_RC124_LABEL="ui vm" "$test_sh" --ui
check "vm --ui: 124 passes through" $((status == 124 ? 0 : 1))
grep -q "^test.sh: ui vm hung (xcslot exit 124); hang report: $work/home/v1/hangs/xcode-7-" "$work/out" \
  && grep -qx 'test.sh: tests started, not finished: stuck(), -\[M.C testHang\]' "$work/out"
check "vm --ui: 124 names the report and its unfinished tests" $?
rm -f "$work/home/v1/hangs/"xcode-7-*
run env PERCOLATOR_UI=vm FAKE_RC124_LABEL="build ui vm" "$test_sh" --ui
check "vm --ui: a hung host build (124) passes through" $((status == 124 ? 0 : 1))
grep -q "^test.sh: ui vm hung (xcslot exit 124); hang report: $work/home/v1/hangs/xcode-7-" "$work/out"
check "vm --ui: a hung host build's report is named" $?
rm -f "$work/home/v1/hangs/"xcode-7-*
run env PERCOLATOR_UI=vm FAKE_RC124_LABEL="boot ui vm" "$test_sh" --ui
grep -q "hang report: $work/home/v1/hangs/xcode-7-" "$work/out"; check "vm --ui: a hung boot's report is named" $?
rm -f "$work/home/v1/hangs/"xcode-7-*
# Another lane's report, newer than this run's (a concurrent run): not ours.
other="$work/home/v1/hangs/xcode-9-9-29991231-235959.txt"
printf 'xcslot hang report\nlabel: test PercolatorCore\n\n== tests started, not finished (most recent first) ==\n  other()\n\n' > "$other"
run env FAKE_RC124_LABEL="test PercolatorSlots" "$test_sh" PercolatorSlots
grep -q "hang report: $work/home/v1/hangs/xcode-7-" "$work/out" && ! grep -q 'other()' "$work/out"
check "124 ignores another lane's newer report" $?
rm -f "$other" "$work/home/v1/hangs/"xcode-7-*
# The same lane's stall snapshot (first time limit, no kill), newer than the kill's report: never taken for it.
stall="$work/home/v1/hangs/stall-xcode-7-7-29991231-235959.txt"
printf 'xcslot hang report\nlabel: test PercolatorSlots\n\n== tests started, not finished (most recent first) ==\n  stalled()\n\n' > "$stall"
run env FAKE_RC124_LABEL="test PercolatorSlots" "$test_sh" PercolatorSlots
grep -q "hang report: $work/home/v1/hangs/xcode-7-" "$work/out" && ! grep -q 'stalled()' "$work/out"
check "124 ignores the lane's stall snapshot" $?
rm -f "$stall" "$work/home/v1/hangs/"xcode-7-*
run env FAKE_RC124_LABEL="test PercolatorCore" FAKE_REPORT='  (unknown: output not captured)\n  (stuck)\n' "$test_sh" PercolatorCore
grep -qx 'test.sh: tests started, not finished: (stuck)' "$work/out"; check "124: placeholders dropped, a name starting with '(' kept" $?

# --ios: hosted unit tests on this worktree's simulator, by UDID (ios-simulator.sh; PERCOLATOR_IOS_SIMULATOR skips it).
run env PERCOLATOR_IOS_SIMULATOR=SIM-1 "$test_sh" --ios
check "--ios: exits 0" $((status == 0 ? 0 : 1))
ios_project="-project $root/apps/ios/PercolatorCompanion.xcodeproj -scheme PercolatorCompanion -destination platform=iOS Simulator,id=SIM-1 -skipPackagePluginValidation"
logged "^xcslot run --weight auto:1 --label build --ios -- xcodebuild build-for-testing $ios_project\$"
check "--ios: build-for-testing under an xcode ticket (auto:1, label 'build --ios')" $?
logged "^xcslot run --weight 1 --label boot --ios -- xcrun simctl bootstatus SIM-1 -b\$"
check "--ios: the simulator boots under a short xcode ticket of its own (label 'boot --ios')" $?
logged "^xcslot run --pool tests --label test --ios -- xcodebuild test-without-building $ios_project -only-testing:PercolatorCompanionTests\$"
check "--ios: test-without-building under the tests pool, no xcode ticket (the simulator by UDID: leased)" $?
in_order 'label build --ios' 'label boot --ios' && in_order 'label boot --ios' 'label test --ios'
check "--ios: build, then boot, then test" $?
run env PERCOLATOR_IOS_SIMULATOR=SIM-1 "$test_sh" --ios -only-testing:PercolatorCompanionTests/AppFlavorTests -quiet
logged "^xcodebuild build-for-testing $ios_project -quiet\$" \
  && logged "^xcodebuild test-without-building $ios_project -only-testing:PercolatorCompanionTests/AppFlavorTests -quiet\$"
check "--ios: a caller's -only-testing replaces the default scope (test step only); extra args reach both steps" $?
run env PERCOLATOR_IOS_SIMULATOR=SIM-1 STUB_BUILD_RC=65 "$test_sh" --ios
check "--ios: a failed build exits with its status" $((status == 65 ? 0 : 1))
! logged 'label boot --ios' && ! logged 'label test --ios'; check "--ios: a failed build boots and tests nothing" $?
run env PERCOLATOR_IOS_SIMULATOR=SIM-1 STUB_BOOT_RC=149 "$test_sh" --ios
check "--ios: a failed boot exits with its status" $((status == 149 ? 0 : 1))
! logged 'label test --ios' && grep -q 'test.sh: booting simulator SIM-1 failed' "$work/out"; check "--ios: a failed boot says so and tests nothing" $?
run env PERCOLATOR_IOS_SIMULATOR=SIM-1 "$test_sh" --ios -configuration Release
check "--ios: Release refused (exit 2)" $((status == 2 ? 0 : 1))
! logged '^xcslot' && grep -q -- '--ios runs only in Debug' "$work/out"; check "--ios: refused Release queues nothing" $?
run env PERCOLATOR_IOS_SIMULATOR=SIM-1 STUB_XCODEBUILD_RC=65 "$test_sh" --ios
check "--ios: the exit status passes through" $((status == 65 ? 0 : 1))
run env PERCOLATOR_IOS_SIMULATOR=SIM-1 STUB_XCODEBUILD_SAY="$restart" "$test_sh" --ios
check "--ios: a relaunched test host fails the lane (exit 1)" $((status == 1 ? 0 : 1))
run env PERCOLATOR_IOS_SIMULATOR=SIM-1 "$test_sh" --ios
logged '^limit test --ios unset$'; check "--ios: no cap by default" $?
run env PERCOLATOR_IOS_SIMULATOR=SIM-1 PERCOLATOR_TEST_MAX_RUN=1h PERCOLATOR_TEST_MAX_RUN_IOS=20m "$test_sh" --ios
logged '^limit test --ios 20m$'; check "--ios: PERCOLATOR_TEST_MAX_RUN_IOS wins" $?
logged '^limit build --ios unset$' && logged '^limit boot --ios unset$'; check "--ios: the lane cap is the test step's only" $?
run env PERCOLATOR_IOS_SIMULATOR=SIM-1 PERCOLATOR_TEST_MAX_RUN_IOS=x "$test_sh" --ios
check "--ios: invalid cap exits 2" $((status == 2 ? 0 : 1))
rm -f "$work/home/v1/hangs/"xcode-7-*
run env PERCOLATOR_IOS_SIMULATOR=SIM-1 FAKE_RC124_LABEL="test --ios" "$test_sh" --ios
check "--ios: 124 passes through" $((status == 124 ? 0 : 1))
grep -q 'test --ios hung (xcslot exit 124); hang report: ' "$work/out"; check "--ios: 124 names the report" $?
rm -f "$work/home/v1/hangs/"xcode-7-*
# This worktree's simulator from the real ios-simulator.sh over stubs.
sim=(PERCOLATOR_XCRUN="$work/bin/sim-xcrun" PERCOLATOR_XCSLOT="$work/bin/sim-xcslot" PERCOLATOR_PGREP="$work/bin/sim-pgrep")
case "$(basename "$root")" in percolator) sim_name=ptr-main-iPhone ;; ptr-?*) sim_name="$(basename "$root")-iPhone" ;; *) sim_name="ptr-$(basename "$root")-iPhone" ;; esac
sim_devices() { printf '{"devices":{"rt":[{"name":"%s","udid":"SIM-9","isAvailable":true,"state":"%s"}]}}' "$sim_name" "$1"; }
# No simulator and none can be made (no device type): nothing queues.
run env "${sim[@]}" "$test_sh" --ios
check "--ios: no simulator exits 1" $((status == 1 ? 0 : 1))
grep -q "no simulator device type named 'iPhone 17'" "$work/out" && grep -q 'no iOS simulator for this worktree' "$work/out"
check "--ios: no simulator says why" $?
! logged '^xcslot run'; check "--ios: no simulator queues nothing" $?
logged "^sim-xcslot sim ensure --name $sim_name --type iPhone 17 --worktree $root\$"; check "--ios: the simulator comes from xcslot sim ensure" $?
# xcodebuild boots the simulator; the lane shuts it down after, unless it was booted before or another run uses it.
run env "${sim[@]}" STUB_SIM_DEVICES="$(sim_devices Shutdown)" "$test_sh" --ios
logged ' -destination platform=iOS Simulator,id=SIM-9 ' && logged '^sim-pgrep -f -- id=SIM-9$' && logged '^sim-xcrun simctl shutdown SIM-9$'
check "--ios: the worktree's simulator by UDID, shut down after the run" $?
in_order 'label test --ios' 'simctl shutdown SIM-9'; check "--ios: shut down only after the run" $?
run env "${sim[@]}" STUB_SIM_DEVICES="$(sim_devices Shutdown)" STUB_XCODEBUILD_RC=65 "$test_sh" --ios
check "--ios: a failed run still exits with its status" $((status == 65 ? 0 : 1))
logged '^sim-xcrun simctl shutdown SIM-9$'; check "--ios: a failed run still shuts the simulator down" $?
run env "${sim[@]}" STUB_SIM_DEVICES="$(sim_devices Booted)" "$test_sh" --ios
! logged 'simctl shutdown'; check "--ios: a simulator booted before the run stays booted" $?
run env "${sim[@]}" STUB_SIM_DEVICES="$(sim_devices Shutdown)" STUB_PGREP_RC=0 "$test_sh" --ios
! logged 'simctl shutdown'; check "--ios: another run on the simulator keeps it booted" $?
run env "${sim[@]}" PERCOLATOR_IOS_SIMULATOR=SIM-1 "$test_sh" --ios
! logged 'simctl shutdown'; check "--ios: a caller-chosen simulator is never shut down" $?
# --ui-ios: UI tests on the same simulator, weight 2, against the Mac-side fixture harness (#431).
ui_ios=(PERCOLATOR_IOS_SIMULATOR=SIM-1 PERCOLATOR_UI_HARNESS_BIN="$work/hbin")
run env "${ui_ios[@]}" "$test_sh" --ui-ios
check "--ui-ios: exits 0" $((status == 0 ? 0 : 1))
logged "^xcslot run --weight auto:1 --label build --ui-ios -- xcodebuild build-for-testing $ios_project\$" \
  && logged "^xcslot run --weight 1 --label boot --ui-ios -- xcrun simctl bootstatus SIM-1 -b\$"
check "--ui-ios: build-for-testing and boot under xcode tickets (weight 1)" $?
logged "^xcslot run --pool tests --label test --ui-ios -- xcodebuild test-without-building $ios_project -only-testing:PercolatorCompanionUITests\$"
check "--ui-ios: test-without-building under the tests pool (label 'test --ui-ios'), PercolatorCompanionUITests only" $?
in_order 'label boot --ui-ios' '^harness --daemon'; check "--ui-ios: the harness starts after build and boot" $?
[[ $(grep -c '^xcodebuild-harness ' "$work/log") == 1 ]]; check "--ui-ios: only the test step sees the harness" $?
harness_root=$(sed -n 's|^harness --daemon [^ ]* --port-file [^ ]* --home-root \(/tmp/pt-[A-Za-z0-9]\{6\}\)$|\1|p' "$work/log")
logged "^harness --daemon $work/hbin/percolatord --port-file $harness_root/harness.port --home-root $harness_root\$"
check "--ui-ios: the harness runs the built percolatord under a run temp root" $?
read -r _ harness_group parent_group < <(grep '^harness-groups ' "$work/log")
[[ -n "$harness_group" && "$harness_group" != "$parent_group" ]]
check "--ui-ios: the harness runs in its own process group (the reap spares test.sh's)" $?
logged '^xcodebuild-harness 4242 token=t0ken$'; check "--ui-ios: the runner gets the harness port and token (TEST_RUNNER_PERCOLATOR_UI_HARNESS{,_TOKEN})" $?
in_order 'label test --ui-ios' 'harness stopped'; check "--ui-ios: the harness is stopped after the run" $?
[[ -n "$harness_root" && ! -e "$harness_root" ]]; check "--ui-ios: the temp root is removed" $?
! logged '^xcslot run .*swift build'; check "--ui-ios: PERCOLATOR_UI_HARNESS_BIN skips the build" $?
run env "${ui_ios[@]}" STUB_XCODEBUILD_RC=65 "$test_sh" --ui-ios
check "--ui-ios: the exit status passes through" $((status == 65 ? 0 : 1))
logged '^harness stopped$'; check "--ui-ios: a failed run still stops the harness" $?
run env "${ui_ios[@]}" STUB_XCODEBUILD_SAY="$restart" "$test_sh" --ui-ios
check "--ui-ios: a relaunched test host fails the lane (exit 1)" $((status == 1 ? 0 : 1))
logged '^harness stopped$'; check "--ui-ios: a relaunch still stops the harness" $?
run env "${ui_ios[@]}" STUB_HARNESS_DIES=1 "$test_sh" --ui-ios
check "--ui-ios: a harness that dies exits 1" $((status == 1 ? 0 : 1))
grep -q 'percolator-ui-harness exited before listening' "$work/out" && ! logged 'label test --ui-ios'
check "--ui-ios: a dead harness says so and queues no test" $?
run env "${ui_ios[@]}" STUB_HARNESS_SILENT=1 PERCOLATOR_UI_HARNESS_WAIT=1 "$test_sh" --ui-ios
check "--ui-ios: a harness that never listens exits 1" $((status == 1 ? 0 : 1))
grep -q 'did not listen in time' "$work/out" && logged '^harness stopped$' && ! logged 'label test --ui-ios'
check "--ui-ios: a silent harness is stopped and no test queues" $?
run env PERCOLATOR_IOS_SIMULATOR=SIM-1 "$test_sh" --ui-ios
logged "^xcslot run --weight auto:1 --label build percolatord -- swift build --package-path $root/packages/PercolatorCore --product percolatord\$" \
  && logged "^xcslot run --weight auto:1 --label build percolator-ui-harness -- swift build --package-path $root/packages/PercolatorCore --product percolator-ui-harness\$"
check "--ui-ios: builds percolatord and the harness, each queued" $?
run env "${ui_ios[@]}" "$test_sh" --ui-ios -configuration Release
check "--ui-ios: Release refused (exit 2)" $((status == 2 ? 0 : 1))
grep -q -- '--ui-ios runs only in Debug' "$work/out" && ! logged '^harness'; check "--ui-ios: refused Release starts nothing" $?
run env "${ui_ios[@]}" PERCOLATOR_TEST_MAX_RUN_IOS=5m PERCOLATOR_TEST_MAX_RUN_UI_IOS=20m "$test_sh" --ui-ios
logged '^limit test --ui-ios 20m$'; check "--ui-ios: PERCOLATOR_TEST_MAX_RUN_UI_IOS caps it" $?
run env "${ui_ios[@]}" FAKE_RC124_LABEL="test --ui-ios" "$test_sh" --ui-ios
check "--ui-ios: 124 passes through" $((status == 124 ? 0 : 1))
grep -q 'test --ui-ios hung (xcslot exit 124); hang report: ' "$work/out"; check "--ui-ios: 124 names the report" $?
rm -f "$work/home/v1/hangs/"xcode-7-*

run env PERCOLATOR_IOS_SIMULATOR=SIM-1 "$test_sh" --mac -configuration Release
grep -q -- '--mac runs only in Debug' "$work/out"; check "--mac: Release refusal still names --mac" $?

run env "$build_sh"
logged '^xcslot run --weight auto:1 --label build -- xcodebuild build'; check "build.sh: auto:1, label 'build'" $?
run env "$build_sh" --ios
logged "^xcslot run --weight auto:1 --label build app --ios -- xcodebuild build -project $root/apps/ios/PercolatorCompanion.xcodeproj -scheme PercolatorCompanion -configuration Debug -destination generic/platform=iOS Simulator -skipPackagePluginValidation\$"
check "build.sh --ios: the iOS app for the generic simulator (label 'build app --ios', not test.sh's build-for-testing key)" $?
run env "$build_sh" --ios --release -quiet
logged '^xcslot run --weight auto:1 --label build app --ios (release) -- ' \
  && logged ' -scheme PercolatorCompanion -configuration Release -destination generic/platform=iOS Simulator -skipPackagePluginValidation -quiet$'
check "build.sh --ios --release: Release (own label), extra args pass through" $?
run env "$build_sh" --release
logged '^xcslot run --weight auto:1 --label build (release) -- xcodebuild build'; check "build.sh --release: label 'build (release)'" $?

run env STUB_XCODEBUILD_RC=9 "$build_sh"
check "build.sh: the exit status passes through" $((status == 9 ? 0 : 1))

echo
if ((failures)); then echo "$failures failed"; exit 1; fi
echo "all passed"
