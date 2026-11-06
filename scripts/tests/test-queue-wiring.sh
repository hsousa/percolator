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

# FAKE_RC75_LABEL: the label that gets "queue full" (exit 75) instead of running.
cat > "$work/bin/xcslot" << 'STUB'
#!/usr/bin/env bash
echo "xcslot $*" >> "$STUB_LOG"
args=("$@")
label=""
for ((i = 0; i < ${#args[@]}; i++)); do
  [[ "${args[i]}" == --label ]] && label=${args[i + 1]}
  if [[ "${args[i]}" == -- ]]; then cmd=("${args[@]:i+1}"); break; fi
done
[[ -n "${FAKE_RC75_LABEL:-}" && "$label" == "$FAKE_RC75_LABEL" ]] && exit 75
exec "${cmd[@]}"
STUB
# swift fails for the package named in STUB_FAIL_PKG; xcodebuild exits STUB_XCODEBUILD_RC.
cat > "$work/bin/swift" << 'STUB'
#!/usr/bin/env bash
echo "swift $*" >> "$STUB_LOG"
[[ -n "${STUB_FAIL_PKG:-}" && "$*" == *"/packages/$STUB_FAIL_PKG"* ]] && exit 1
exit 0
STUB
cat > "$work/bin/xcodebuild" << 'STUB'
#!/usr/bin/env bash
echo "xcodebuild $*" >> "$STUB_LOG"
exit "${STUB_XCODEBUILD_RC:-0}"
STUB
printf '#!/usr/bin/env bash\necho "xcodegen $*" >> "$STUB_LOG"\n' > "$work/bin/xcodegen"
# Stands in for scripts/browser-host/test.sh (PERCOLATOR_BROWSER_HOST_TEST); exits STUB_HOST_RC.
printf '#!/usr/bin/env bash\necho "browser-host-test $*" >> "$STUB_LOG"\nexit "${STUB_HOST_RC:-0}"\n' > "$work/bin/browser-host-test"
chmod +x "$work/bin/"*

run() { # run <env assignments...> <script> [args]; sets $status, log in $work/log, output in $work/out
  : > "$work/log"
  env -u CI -u PERCOLATOR_UI_IN_VM PATH="$work/bin:/usr/bin:/bin" STUB_LOG="$work/log" \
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
for pkg in PercolatorProtocol PercolatorSlots PercolatorCore PercolatorClient PercolatorUI; do
  logged "^xcslot run --weight 1 --label test $pkg -- swift test --package-path $root/packages/$pkg\$"; check "package lane queues $pkg (weight 1, label 'test $pkg')" $?
done

logged "^xcslot run --weight 1 --label test BrowserHost -- $work/bin/browser-host-test\$" && logged '^browser-host-test $'
check "all packages: the browser host tests queue too (weight 1, label 'test BrowserHost')" $?
in_order() { [[ $(grep -n -m1 -e "$1" "$work/log" | cut -d: -f1) -lt $(grep -n -m1 -e "$2" "$work/log" | cut -d: -f1) ]]; }
in_order 'label test PercolatorUI' 'label test BrowserHost'; check "all packages: the browser host tests run last" $?

run env STUB_HOST_RC=1 "$test_sh"
check "failing browser host tests make the run exit 1" $((status == 1 ? 0 : 1))
[[ $(grep -c '^swift ' "$work/log") == 5 ]]; check "failing browser host tests still run every package" $?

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
logged "^xcslot run --weight 1 --label test PercolatorCore -- swift test --package-path $root/packages/PercolatorCore --filter Config\$"; check "one package: extra args reach swift test" $?
[[ $(grep -c '^xcslot' "$work/log") == 1 ]]; check "one package: queues exactly once" $?
run env "$test_sh" --filter Config
! logged 'BrowserHost'; check "all packages with extra args: no browser host tests" $?

run env STUB_FAIL_PKG=PercolatorCore "$test_sh"
check "a failing package makes the run exit 1" $((status == 1 ? 0 : 1))
[[ $(grep -c '^swift ' "$work/log") == 5 ]]; check "a failing package does not stop the others" $?

run env FAKE_RC75_LABEL="test PercolatorSlots" "$test_sh"
check "queue full (75) exits 75" $((status == 75 ? 0 : 1))
grep -q 'queue full (xcslot exit 75), stopping' "$work/out"; check "queue full says so" $?
! logged 'PercolatorCore' && ! logged 'PercolatorClient'; check "queue full does not run the next packages" $?

run env "$test_sh" --mac
logged '^xcslot run --weight 1 --label test --mac -- xcodebuild test'; check "--mac: weight 1, label 'test --mac'" $?

run env STUB_XCODEBUILD_RC=7 "$test_sh" --mac
check "--mac: the exit status passes through" $((status == 7 ? 0 : 1))

run env PERCOLATOR_UI=local PERCOLATOR_ALLOW_LOCAL=1 "$test_sh" --ui
logged '^xcslot run --weight 2 --label test --ui -- xcodebuild test'; check "local --ui: weight 2, label 'test --ui'" $?

run env "$build_sh"
logged '^xcslot run --weight 1 --label build -- xcodebuild build'; check "build.sh: weight 1, label 'build'" $?

run env STUB_XCODEBUILD_RC=9 "$build_sh"
check "build.sh: the exit status passes through" $((status == 9 ? 0 : 1))

echo
if ((failures)); then echo "$failures failed"; exit 1; fi
echo "all passed"
