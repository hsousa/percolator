#!/usr/bin/env bash
# Tests scripts/ios-simulator.sh (this worktree's iOS simulator: lookup, create, xcslot registry) with stub `xcrun`,
# `xcslot` and `lockf`. The script runs from copies under fake checkouts, so the checkout name drives the simulator's.
# Run: scripts/tests/test-ios-simulator.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
script="$here/../ios-simulator.sh"
work=$(cd -- "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
failures=0
mkdir -p "$work/bin"

# xcrun: `simctl list devices|devicetypes|runtimes ... -j` print $STUB_DIR/{devices,devicetypes,runtimes}.json;
# `simctl create` prints $STUB_NEW_UDID. Every call is logged.
cat > "$work/bin/xcrun" << 'STUB'
#!/usr/bin/env bash
echo "xcrun $*" >> "$STUB_LOG"
[[ "$1" == simctl ]] || exit 1
case "$2" in
  list) cat "$STUB_DIR/$3.json" ;;
  create) echo "$STUB_NEW_UDID" ;;
  *) exit 1 ;;
esac
STUB
# xcslot: `sim list --json` prints $STUB_DIR/registry.json (exit 1 when STUB_XCSLOT_FAIL is set); register exits
# STUB_REGISTER_RC.
cat > "$work/bin/xcslot" << 'STUB'
#!/usr/bin/env bash
echo "xcslot $*" >> "$STUB_LOG"
[[ -n "${STUB_XCSLOT_FAIL:-}" ]] && exit 1
case "$1 $2" in
  "sim list") cat "$STUB_DIR/registry.json" ;;
  "sim register") exit "${STUB_REGISTER_RC:-0}" ;;
esac
exit 0
STUB
# lockf -k -t <secs> <file> <command...>: logs, then runs the command.
cat > "$work/bin/lockf" << 'STUB'
#!/usr/bin/env bash
echo "lockf $1 $2 $3 $4" >> "$STUB_LOG"
shift 4
exec "$@"
STUB
chmod +x "$work/bin/"*

checkout() { # checkout <name>: a fake checkout holding a copy of the script; prints its root
  mkdir -p "$work/$1/scripts"
  cp "$script" "$work/$1/scripts/ios-simulator.sh"
  echo "$work/$1"
}

device() { # device <name> <udid> [isAvailable]
  printf '{"name":"%s","udid":"%s","isAvailable":%s}' "$1" "$2" "${3:-true}"
}

devices() { # devices <runtime key> <device json>...: one runtime's devices
  local key=$1
  shift
  local IFS=,
  printf '{"devices":{"%s":[%s]}}' "$key" "$*" > "$work/stubs/devices.json"
}

reset_stubs() {
  rm -rf "$work/stubs"
  mkdir -p "$work/stubs"
  echo '{"devices":{}}' > "$work/stubs/devices.json"
  echo '[]' > "$work/stubs/registry.json"
  cat > "$work/stubs/devicetypes.json" << 'JSON'
{"devicetypes":[{"name":"iPhone 17","identifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17"},
 {"name":"iPhone Duo","identifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"}]}
JSON
  # The newest runtime lacks iPhone 17: the newest one that supports it wins (27.0 over 26.5), not the newest overall.
  cat > "$work/stubs/runtimes.json" << 'JSON'
{"runtimes":[
 {"platform":"iOS","isAvailable":true,"version":"26.5","identifier":"rt-26-5","supportedDeviceTypes":[{"identifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17"}]},
 {"platform":"iOS","isAvailable":true,"version":"27.0","identifier":"rt-27-0","supportedDeviceTypes":[{"identifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17"}]},
 {"platform":"iOS","isAvailable":true,"version":"27.1","identifier":"rt-27-1","supportedDeviceTypes":[{"identifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"}]},
 {"platform":"tvOS","isAvailable":true,"version":"28.0","identifier":"rt-tv","supportedDeviceTypes":[{"identifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17"}]}
]}
JSON
}

run() { # run <checkout root> [env assignments...]; sets $status, stdout in $work/out, stderr in $work/err
  local root=$1
  shift
  : > "$work/log"
  env -u PERCOLATOR_IOS_SIMULATOR -u PERCOLATOR_IOS_DEVICE_TYPE -u PERCOLATOR_IOS_SIM_LOCKED STUB_LOG="$work/log" \
    STUB_DIR="$work/stubs" STUB_NEW_UDID=NEW-UDID PERCOLATOR_XCRUN="$work/bin/xcrun" PERCOLATOR_XCSLOT="$work/bin/xcslot" \
    PERCOLATOR_LOCKF="$work/bin/lockf" TMPDIR="$work/tmp/" "$@" "$root/scripts/ios-simulator.sh" > "$work/out" 2> "$work/err"
  status=$?
}

check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else
    echo "FAIL $1"
    failures=$((failures + 1))
    sed 's/^/     out | /' "$work/out"
    sed 's/^/     err | /' "$work/err"
    sed 's/^/     log | /' "$work/log"
  fi
}
logged() { grep -q -- "$1" "$work/log"; }
out_is() { [[ "$(cat "$work/out")" == "$1" ]]; }

wt=$(checkout ptr-4)

reset_stubs
run "$wt"
check "missing: exits 0" $((status == 0 ? 0 : 1))
logged '^xcrun simctl create ptr-4-iPhone com.apple.CoreSimulator.SimDeviceType.iPhone-17 rt-27-0$'
check "missing: creates ptr-<slug>-iPhone on the newest iOS runtime supporting the type" $?
out_is NEW-UDID; check "missing: stdout is the new UDID only" $?
logged "^xcslot sim register NEW-UDID --worktree $wt\$"; check "missing: registers it to this worktree" $?
logged '^xcslot sim prune$'; check "missing: prunes simulators of gone worktrees after creating" $?
logged "^lockf -k -t 300 $work/tmp/percolator-ios-simulator-ptr-4-iPhone.lock\$"; check "runs under a per-simulator lockf" $?

reset_stubs
devices rt-27-0 "$(device ptr-4-iPhone OLD-UDID)"
run "$wt"
out_is OLD-UDID; check "existing, unregistered: reuses it" $?
! logged 'simctl create' && ! logged 'sim prune'; check "existing: no create, no prune" $?
logged "^xcslot sim register OLD-UDID --worktree $wt\$"; check "existing, unregistered: registers it" $?

reset_stubs
devices rt-27-0 "$(device ptr-4-iPhone OLD-UDID)"
printf '[{"udid":"OLD-UDID","worktree":"%s","registeredAt":"2026-11-11T00:00:00Z"}]' "$wt" > "$work/stubs/registry.json"
run "$wt"
out_is OLD-UDID && ! logged 'sim register'; check "existing, registered here: no re-register" $?

reset_stubs
other=$(checkout 4)
devices rt-27-0 "$(device ptr-4-iPhone OLD-UDID)"
printf '[{"udid":"OLD-UDID","worktree":"%s","registeredAt":"2026-11-11T00:00:00Z"}]' "$other" > "$work/stubs/registry.json"
run "$wt"
check "registered to another live checkout: exits 1" $((status == 1 ? 0 : 1))
[[ ! -s "$work/out" ]] && grep -q "belongs to $other" "$work/err"; check "registered elsewhere: names the other checkout, prints no UDID" $?
! logged 'sim register' && ! logged 'simctl create'; check "registered elsewhere: touches nothing" $?

reset_stubs
devices rt-27-0 "$(device ptr-4-iPhone OLD-UDID)"
printf '[{"udid":"OLD-UDID","worktree":"%s","registeredAt":"2026-11-11T00:00:00Z"}]' "$work/gone" > "$work/stubs/registry.json"
run "$wt"
out_is OLD-UDID && logged "^xcslot sim register OLD-UDID --worktree $wt\$"; check "registered to a gone checkout: adopts it" $?

reset_stubs
devices rt-26-5 "$(device ptr-4-iPhone STRANDED false)"
run "$wt"
out_is NEW-UDID && logged 'simctl create ptr-4-iPhone'; check "a same-named simulator on a removed runtime counts as missing" $?

reset_stubs
printf '{"devices":{"rt-26-5":[%s],"rt-27-0":[%s]}}' "$(device ptr-4-iPhone OLDER)" "$(device ptr-4-iPhone NEWER)" > "$work/stubs/devices.json"
run "$wt"
out_is NEWER; check "same name on two runtimes: the newest runtime's" $?
reset_stubs
printf '{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-10":[%s],"com.apple.CoreSimulator.SimRuntime.iOS-27-2":[%s]}}' \
  "$(device ptr-4-iPhone TEN)" "$(device ptr-4-iPhone TWO)" > "$work/stubs/devices.json"
run "$wt"
out_is TEN; check "runtimes compare by version, not as strings (iOS 27.10 over 27.2)" $?

reset_stubs
run "$(checkout feature-x)"
logged '^xcrun simctl create ptr-feature-x-iPhone '; check "a checkout without the ptr- prefix: ptr-<name>-iPhone" $?
reset_stubs
run "$(checkout percolator)"
logged '^xcrun simctl create ptr-main-iPhone '; check "the main checkout: ptr-main-iPhone" $?

reset_stubs
run "$wt" PERCOLATOR_IOS_DEVICE_TYPE="iPhone Duo"
logged '^xcrun simctl create ptr-4-iPhone com.apple.CoreSimulator.SimDeviceType.iPhone-Duo rt-27-1$'
check "PERCOLATOR_IOS_DEVICE_TYPE picks the type (and its runtime)" $?
reset_stubs
run "$wt" PERCOLATOR_IOS_DEVICE_TYPE="iPhone 1"
check "unknown device type: exits 1" $((status == 1 ? 0 : 1))
grep -q "no simulator device type named 'iPhone 1'" "$work/err" && ! logged 'simctl create'; check "unknown device type: says so, creates nothing" $?
reset_stubs
echo '{"runtimes":[]}' > "$work/stubs/runtimes.json"
run "$wt"
check "no runtime supports the type: exits 1" $((status == 1 ? 0 : 1))
grep -q 'no available iOS runtime supports' "$work/err"; check "no runtime: says so" $?

reset_stubs
run "$wt" STUB_REGISTER_RC=3
check "register failure: still exits 0" $((status == 0 ? 0 : 1))
out_is NEW-UDID && grep -q 'could not register ptr-4-iPhone (NEW-UDID)' "$work/err"; check "register failure: UDID printed, note on stderr" $?
reset_stubs
devices rt-27-0 "$(device ptr-4-iPhone OLD-UDID)"
run "$wt" STUB_XCSLOT_FAIL=1
out_is OLD-UDID; check "xcslot unavailable: the existing simulator is still used" $?

reset_stubs
run "$wt" PERCOLATOR_IOS_SIMULATOR=GIVEN
out_is GIVEN && [[ ! -s "$work/log" ]]; check "PERCOLATOR_IOS_SIMULATOR: used as is, nothing looked up or locked" $?

echo
if ((failures)); then echo "$failures failed"; exit 1; fi
echo "all passed"
