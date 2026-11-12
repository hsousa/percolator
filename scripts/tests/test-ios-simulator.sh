#!/usr/bin/env bash
# Tests scripts/ios-simulator.sh (this worktree's iOS simulator name + `xcslot sim ensure`) with a stub `xcslot`. The
# script runs from copies under fake checkouts, so the checkout name drives the simulator's. Lookup/create/registry
# rules: PercolatorSlots `SimEnsureTests`/`SimEnsureCLITests`.
# Run: scripts/tests/test-ios-simulator.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
script="$here/../ios-simulator.sh"
work=$(cd -- "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
failures=0
mkdir -p "$work/bin"

# xcslot: logs its argv (one line, args joined by '|'), prints STUB_UDID, exits STUB_RC.
cat > "$work/bin/xcslot" << 'STUB'
#!/usr/bin/env bash
(IFS='|'; echo "xcslot|$*") >> "$STUB_LOG"
[[ -n "${STUB_UDID:-}" ]] && echo "$STUB_UDID"
echo "note on stderr" >&2
exit "${STUB_RC:-0}"
STUB
chmod +x "$work/bin/"*

checkout() { # checkout <name>: a fake checkout holding a copy of the script; prints its root
  mkdir -p "$work/$1/scripts"
  cp "$script" "$work/$1/scripts/ios-simulator.sh"
  echo "$work/$1"
}

run() { # run <checkout root> [env assignments...]; sets $status, stdout in $work/out, stderr in $work/err
  local root=$1
  shift
  : > "$work/log"
  env -u PERCOLATOR_IOS_SIMULATOR -u PERCOLATOR_IOS_DEVICE_TYPE STUB_LOG="$work/log" STUB_UDID=THE-UDID \
    PERCOLATOR_XCSLOT="$work/bin/xcslot" "$@" "$root/scripts/ios-simulator.sh" > "$work/out" 2> "$work/err"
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
logged() { grep -qx -- "$1" "$work/log"; }
out_is() { [[ "$(cat "$work/out")" == "$1" ]]; }

wt=$(checkout ptr-4)
run "$wt"
check "exits 0" $((status == 0 ? 0 : 1))
logged "xcslot|sim|ensure|--name|ptr-4-iPhone|--type|iPhone 17|--worktree|$wt"
check "xcslot sim ensure: ptr-<slug>-iPhone, iPhone 17, this worktree" $?
out_is THE-UDID; check "stdout is xcslot's UDID only" $?
grep -q 'note on stderr' "$work/err"; check "xcslot's notes stay on stderr" $?

run "$(checkout feature-x)"
logged "xcslot|sim|ensure|--name|ptr-feature-x-iPhone|--type|iPhone 17|--worktree|$work/feature-x"
check "a checkout without the ptr- prefix: ptr-<name>-iPhone" $?
run "$(checkout percolator)"
grep -q -- '--name|ptr-main-iPhone|' "$work/log"; check "the main checkout: ptr-main-iPhone" $?

run "$wt" PERCOLATOR_IOS_DEVICE_TYPE="iPhone Duo"
grep -q -- '|--type|iPhone Duo|' "$work/log"; check "PERCOLATOR_IOS_DEVICE_TYPE picks the type" $?

run "$wt" STUB_RC=1 STUB_UDID=
check "xcslot failure: its status passes through" $((status == 1 ? 0 : 1))
[[ ! -s "$work/out" ]]; check "xcslot failure: no UDID" $?

run "$wt" STUB_RC=64 STUB_UDID=
check "an xcslot without sim ensure (64): exits 64" $((status == 64 ? 0 : 1))
grep -q "xcslot has no 'sim ensure'; update it (scripts/install-xcslot.sh)" "$work/err"; check "64: says to update xcslot" $?
run "$wt" STUB_RC=1 STUB_UDID=
! grep -q 'update it' "$work/err"; check "other failures: no update hint" $?

run "$wt" PERCOLATOR_IOS_SIMULATOR=GIVEN
out_is GIVEN && [[ ! -s "$work/log" ]]; check "PERCOLATOR_IOS_SIMULATOR: used as is, xcslot not called" $?

echo
if ((failures)); then echo "$failures failed"; exit 1; fi
echo "all passed"
