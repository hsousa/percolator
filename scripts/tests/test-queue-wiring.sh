#!/usr/bin/env bash
# Tests that test.sh and build.sh run plain `swift`/`xcodebuild` (#1011: the shims on PATH queue them) with the right
# arguments, and stop or fail on the shims' exit codes, with fake tools on PATH that log their argv.
# Run: scripts/tests/test-queue-wiring.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
root=$(cd -- "$here/../.." &> /dev/null && pwd)
test_sh="$here/../test.sh"
build_sh="$here/../build.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
mkdir -p "$work/bin" "$work/xbin" "$work/hbin"

# swift: logs, exits STUB_SWIFT_RC (or 1 for the package in STUB_FAIL_PKG); `--show-bin-path` prints $work/hbin.
cat > "$work/bin/swift" << 'STUB'
#!/usr/bin/env bash
for arg; do [[ "$arg" == --show-bin-path ]] && { echo "$STUB_HBIN"; exit 0; }; done
echo "swift $*" >> "$STUB_LOG"
[[ -d "${PERCOLATOR_TEST_ROOT:-/nonexistent}" ]] && echo "swift-root yes" >> "$STUB_LOG"
echo "swift-allow ${XCSLOT_ALLOW_NO_TESTS-unset}" >> "$STUB_LOG"
echo "swift-width ${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH-unset}" >> "$STUB_LOG"
[[ -n "${STUB_FAIL_PKG:-}" && " $* " == *"/$STUB_FAIL_PKG "* ]] && exit 1
exit "${STUB_SWIFT_RC:-0}"
STUB
# xcodebuild: logs argv and cwd, the harness env when set; exits STUB_XCODEBUILD_RC.
cat > "$work/bin/xcodebuild" << 'STUB'
#!/usr/bin/env bash
echo "xcodebuild $*" >> "$STUB_LOG"
echo "xcodebuild-cwd $PWD" >> "$STUB_LOG"
[[ -n "${TEST_RUNNER_PERCOLATOR_UI_HARNESS:-}" ]] && echo "xcodebuild-harness $TEST_RUNNER_PERCOLATOR_UI_HARNESS token=${TEST_RUNNER_PERCOLATOR_UI_HARNESS_TOKEN:-}" >> "$STUB_LOG"
exit "${STUB_XCODEBUILD_RC:-0}"
STUB
# An `xcslot` on PATH (only with $work/xbin first): logs and runs the command after `--`, or exits STUB_XCSLOT_RC.
cat > "$work/xbin/xcslot" << 'STUB'
#!/usr/bin/env bash
echo "xcslot $*" >> "$STUB_LOG"
[[ -n "${STUB_XCSLOT_RC:-}" ]] && exit "$STUB_XCSLOT_RC"
while [[ $# -gt 0 && "$1" != -- ]]; do shift; done
shift
exec "$@"
STUB
# Stands in for scripts/browser-host/test.sh (PERCOLATOR_BROWSER_HOST_TEST); exits STUB_HOST_RC.
printf '#!/usr/bin/env bash\necho "browser-host-test $*" >> "$STUB_LOG"\nexit "${STUB_HOST_RC:-0}"\n' > "$work/bin/browser-host-test"
# --ui-ios's fixture harness: logs its argv, writes port 4242 (exits 1 at once with STUB_HARNESS_DIES), logs
# "harness stopped" on SIGTERM.
cat > "$work/hbin/percolator-ui-harness" << 'STUB'
#!/usr/bin/env bash
echo "harness $*" >> "$STUB_LOG"
[[ -n "${STUB_HARNESS_DIES:-}" ]] && exit 1
while [[ $# -gt 0 ]]; do [[ "$1" == --port-file ]] && port_file=$2; shift; done
trap 'echo "harness stopped" >> "$STUB_LOG"; rm -f "$port_file"; exit 0' TERM
echo "4242 t0ken" > "$port_file"
while true; do sleep 0.1; done
STUB
chmod +x "$work/bin/"* "$work/xbin/"* "$work/hbin/"*

# run [PATH prefix] -- <env assignments...> <script> [args]: sets $status; log in $work/log, output in $work/out.
run() {
  local path="$work/bin"
  if [[ "$1" == --xcslot ]]; then path="$work/xbin:$work/bin"; shift; fi
  : > "$work/log"
  env -u PERCOLATOR_IOS_DEVICE_TYPE PATH="$path:/usr/bin:/bin" STUB_LOG="$work/log" STUB_HBIN="$work/hbin" \
    PERCOLATOR_BROWSER_HOST_TEST="$work/bin/browser-host-test" "$@" > "$work/out" 2>&1
  status=$?
}
check() { # check <name> <condition result>
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/log" "$work/out"; fi
}
has() { grep -qF -- "$1" "$work/log"; }
lacks() { ! grep -qF -- "$1" "$work/log"; }

# Package lanes: plain `swift test`, own temp root, width 64; iOS build for the shared packages; never xcslot.
run --xcslot "$test_sh" PercolatorProtocol
check "a package lane runs plain swift test" $([[ $status -eq 0 ]] && has "swift test --package-path $root/packages/PercolatorProtocol" && lacks "xcslot " && echo 0 || echo 1)
check "the lane gets its temp root and width 64" $(has "swift-root yes" && has "swift-width 64" && echo 0 || echo 1)
check "the iOS build is plain xcodebuild in the lane's scratch" $(has "-destination generic/platform=iOS -skipPackagePluginValidation -derivedDataPath $root/packages/PercolatorProtocol/.build/ios-derived-data" && echo 0 || echo 1)
run "$test_sh" PercolatorCore --filter Config
check "PercolatorCore's lane gets width 16 (#1331)" $(has "swift-width 16" && echo 0 || echo 1)
check "a scoped run skips the iOS build" $([[ $status -eq 0 ]] && has "swift test --package-path $root/packages/PercolatorCore --filter Config" && lacks "xcodebuild" && echo 0 || echo 1)
check "one package's filter must match" $(has "swift-allow unset" && lacks "swift-allow 1" && echo 0 || echo 1)
run "$test_sh" --filter Config
check "a filter over every package may match nothing in some" $([[ $status -eq 0 ]] && has "swift-allow 1" && lacks "swift-allow unset" && echo 0 || echo 1)
run "$test_sh" PercolatorUI --filter Transcript
check "PercolatorUI's lane gets width 8 (#1543)" $(has "swift-width 8" && echo 0 || echo 1)
run "$test_sh" --guards
check "the guards lane gets width 8 (#1554)" $(has "swift-width 8" && echo 0 || echo 1)
run "$test_sh" PercolatorUI --build
check "--build builds with tests" $(has "swift build --package-path $root/packages/PercolatorUI --build-tests" && lacks "swift test" && echo 0 || echo 1)
run "$test_sh" --guards
check "--guards runs Protocol filtered to the guard suites" $([[ $status -eq 0 ]] && has "swift test --package-path $root/packages/PercolatorProtocol --filter AgentsDocSizeGuardTests|" && lacks "xcodebuild" && lacks "browser-host-test" && echo 0 || echo 1)
run "$test_sh" --guards --filter X
check "--guards takes no filter of its own" $([[ $status -eq 2 ]] && lacks "swift test" && echo 0 || echo 1)
run "$test_sh" --guards --event-stream-output-path "$work/events"
check "--guards passes an event stream path on" $([[ $status -eq 0 ]] && has "--event-stream-output-path $work/events" && lacks "xcodebuild" && echo 0 || echo 1)
run "$test_sh" --website
check "--website is refused, naming its script" $([[ $status -eq 2 ]] && lacks "swift test" && lacks "browser-host-test" && grep -qF "scripts/website.sh build" "$work/out" && echo 0 || echo 1)
run "$test_sh" ProjectFormatCheck
check "a tools package lane" $(has "swift test --package-path $root/tools/ProjectFormatCheck" && echo 0 || echo 1)
run STUB_FAIL_PKG=PercolatorSlots "$test_sh"
check "a failing package fails the run, the rest still runs" $([[ $status -eq 1 ]] && has "packages/PercolatorCore" && has "browser-host-test" && echo 0 || echo 1)
run STUB_SWIFT_RC=75 "$test_sh"
check "queue full (75) stops at once" $([[ $status -eq 75 ]] && lacks "packages/PercolatorSlots" && lacks "browser-host-test" && echo 0 || echo 1)
run STUB_SWIFT_RC=124 "$test_sh"
check "a hung lane (124) wins over failures, and skips that lane's iOS build" $([[ $status -eq 124 ]] && lacks "generic/platform=iOS" && echo 0 || echo 1)
run "$test_sh" PercolatorUI --enable-code-coverage
check "--enable-code-coverage is refused" $([[ $status -eq 2 ]] && lacks "swift test" && echo 0 || echo 1)

# BrowserHost: `xcslot run` when xcslot is on PATH, else directly.
run --xcslot "$test_sh" --host
check "--host queues through xcslot on PATH" $([[ $status -eq 0 ]] && has 'xcslot run --weight auto:1 --label test BrowserHost --' && has "browser-host-test" && echo 0 || echo 1)
run "$test_sh" BrowserHost
check "--host runs directly without xcslot" $([[ $status -eq 0 ]] && has "browser-host-test" && lacks "xcslot " && echo 0 || echo 1)
run --xcslot STUB_XCSLOT_RC=75 "$test_sh" --host
check "--host queue full is 75" $([[ $status -eq 75 ]] && echo 0 || echo 1)

# App lanes: one plain `xcodebuild test`.
run "$test_sh" --mac
check "--mac is one xcodebuild test of the unit tests" $(has "xcodebuild test -project $root/apps/mac/Percolator.xcodeproj -scheme Percolator -destination platform=macOS -skipPackagePluginValidation -only-testing:PercolatorMacTests" && echo 0 || echo 1)
run "$test_sh" --mac -only-testing:PercolatorMacTests/A
check "--mac: a caller scope replaces the default" $(has "-skipPackagePluginValidation -only-testing:PercolatorMacTests/A" && lacks "-only-testing:PercolatorMacTests -only" && echo 0 || echo 1)
run "$test_sh" --mac -configuration Release
check "--mac refuses Release" $([[ $status -eq 2 ]] && lacks "xcodebuild" && echo 0 || echo 1)
run STUB_XCODEBUILD_RC=65 "$test_sh" --ui -only-testing:PercolatorMacUITests/SidebarUITests
check "--ui is one xcodebuild test; its status is the lane's" $([[ $status -eq 65 ]] && has "-destination platform=macOS -skipPackagePluginValidation -only-testing:PercolatorMacUITests/SidebarUITests" && echo 0 || echo 1)
run "$test_sh" --ios
check "--ios names the device type (the shim isolates it)" $(has "xcodebuild test -project $root/apps/ios/PercolatorCompanion.xcodeproj -scheme PercolatorCompanion -destination platform=iOS Simulator,name=iPhone 17 -skipPackagePluginValidation -only-testing:PercolatorCompanionTests" && echo 0 || echo 1)
run PERCOLATOR_IOS_DEVICE_TYPE="iPad Air" "$test_sh" --ios
check "--ios takes another device type" $(has "name=iPad Air" && echo 0 || echo 1)
run PERCOLATOR_UI_HARNESS_BIN="$work/hbin" "$test_sh" --ui-ios
check "--ui-ios hands the harness port and token to the runner and stops it" $([[ $status -eq 0 ]] && has "xcodebuild-harness 4242 token=t0ken" && has "-only-testing:PercolatorCompanionUITests" && has "harness stopped" && echo 0 || echo 1)
run "$test_sh" --ui-ios
check "--ui-ios builds the daemon and the harness with plain swift build" $(has "swift build --package-path $root/packages/PercolatorCore --product percolatord" && has "swift build --package-path $root/packages/PercolatorCore --product percolator-ui-harness" && echo 0 || echo 1)
run PERCOLATOR_UI_HARNESS_BIN="$work/hbin" STUB_HARNESS_DIES=1 "$test_sh" --ui-ios
check "--ui-ios: a harness that dies fails before xcodebuild" $([[ $status -eq 1 ]] && lacks "xcodebuild test" && echo 0 || echo 1)

# build.sh: plain xcodebuild build.
run "$build_sh" -quiet
check "build.sh builds the Mac app" $(has "xcodebuild build -project $root/apps/mac/Percolator.xcodeproj -scheme Percolator -configuration Debug -destination platform=macOS -skipPackagePluginValidation -quiet" && echo 0 || echo 1)
run "$build_sh" --ios --release
check "build.sh --ios --release" $(has "-scheme PercolatorCompanion -configuration Release -destination generic/platform=iOS Simulator" && echo 0 || echo 1)
run STUB_XCODEBUILD_RC=65 "$build_sh"
check "build.sh exits with xcodebuild's status" $([[ $status -eq 65 ]] && echo 0 || echo 1)

echo
if ((failures)); then echo "$failures failed"; exit 1; fi
echo "all passed"
