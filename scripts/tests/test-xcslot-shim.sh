#!/usr/bin/env bash
# Tests for scripts/xcslot (the shim). Run: scripts/tests/test-xcslot-shim.sh
# The first run builds the real xcslot into packages/PercolatorSlots/.build/shim, which may take a while.
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
shim="$here/../xcslot"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

# A package that cannot build.
mkdir -p "$work/broken"
echo 'this is not a package' > "$work/broken/Package.swift"

run() { # run <env assignments...> <shim args>; sets $status, output in $work/out
  env XCSLOT_HOME="$work/home" "$@" > "$work/out" 2>&1
  status=$?
}

check() { # check <description> <condition-status>
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out"; fi
}

# PATH with swift but without a user-installed xcslot, so the shim has to build the repo copy.
# The toolchain's swift, never an xcslot `swift` shim from the caller's PATH (that would queue every build here).
real_swift=$(xcrun -f swift)
swift_dir=$(dirname "$real_swift")
safe_path="$swift_dir:/usr/bin:/bin"
if PATH="$safe_path" command -v xcslot > /dev/null; then
  echo "skip: an xcslot is on the PATH next to swift; cannot test the repo build"; exit 0
fi

run env PATH="$safe_path" "$shim" run --label t -- echo hello
check "not on PATH: builds and runs the command" $((status == 0 ? 0 : 1))
grep -q '^hello$' "$work/out"; check "the command's output arrives" $?

run env PATH="$safe_path" "$shim" run --label t -- sh -c 'exit 7'
check "the command's exit status passes through" $((status == 7 ? 0 : 1))

# An agent session's PATH: a `swift` shim (stand-in: logs XCSLOT_DISABLE, passes through) and no xcslot. The self-build
# must bypass the queue (#602); the queued command must not inherit the bypass.
mkdir -p "$work/shimbin"
printf '#!/bin/sh\necho "$1 XCSLOT_DISABLE=${XCSLOT_DISABLE:-}" >> "%s"\nexec "%s" "$@"\n' "$work/swift.log" "$real_swift" \
  > "$work/shimbin/swift"
chmod +x "$work/shimbin/swift"
run env PATH="$work/shimbin:$safe_path" "$shim" run --label t -- sh -c 'echo "child XCSLOT_DISABLE=${XCSLOT_DISABLE:-}"'
check "shimmed swift: builds and runs the command" $((status == 0 ? 0 : 1))
grep -qx 'build XCSLOT_DISABLE=1' "$work/swift.log" && ! grep -qv 'XCSLOT_DISABLE=1$' "$work/swift.log"
check "the self-build bypasses the queue" $?
grep -qx 'child XCSLOT_DISABLE=' "$work/out"; check "the queued command does not inherit the bypass" $?

: > "$work/swift.log"
run env PATH="$work/shimbin:$safe_path" "$shim" status
check "status runs through a shimmed swift" $((status == 0 ? 0 : 1))
grep -qx 'build XCSLOT_DISABLE=1' "$work/swift.log"; check "status's self-build bypasses the queue" $?

run env PATH="$safe_path" XCSLOT_PACKAGE="$work/broken" "$shim" run --label t -- echo unqueued
check "a build failure still runs the command" $((status == 0 ? 0 : 1))
grep -q 'xcslot unavailable, running unqueued' "$work/out"; check "a build failure warns" $?
grep -q '^unqueued$' "$work/out"; check "the command ran after the warning" $?

run env PATH="$safe_path" XCSLOT_PACKAGE="$work/broken" "$shim" status
check "a build failure on a non-run subcommand exits 69" $((status == 69 ? 0 : 1))

run env PATH="$safe_path" XCSLOT_PACKAGE="$work/broken" XCSLOT_DISABLE=1 "$shim" run --label t -- sh -c 'echo disabled; exit 3'
check "XCSLOT_DISABLE=1 passes the status through" $((status == 3 ? 0 : 1))
grep -q '^disabled$' "$work/out" && ! grep -qE 'unavailable|error|Compiling' "$work/out"; check "XCSLOT_DISABLE=1 does not build or warn" $?

mkdir -p "$work/fakebin"
printf '#!/bin/sh\necho from-path\n' > "$work/fakebin/xcslot"
chmod +x "$work/fakebin/xcslot"
run env PATH="$work/fakebin:$safe_path" XCSLOT_PACKAGE="$work/broken" "$shim" run -- true
grep -q '^from-path$' "$work/out"; check "an xcslot on PATH wins" $?

echo
if ((failures)); then echo "$failures failed"; exit 1; fi
echo "all passed"
