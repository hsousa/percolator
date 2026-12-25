#!/usr/bin/env bash
# Tests for scripts/integrate-lock.sh (/ptr:done's machine-wide integration lock, #838): two throwaway worktrees (git
# repos) sharing the real xcslot queue (this checkout's, scripts/checkout-xcslot.sh) in a throwaway XCSLOT_HOME (the first
# run builds xcslot; may take a while).
# Run: scripts/tests/test-integrate-lock.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
script="$here/../integrate-lock.sh"
work=$(mktemp -d)
export XCSLOT_HOME="$work/slots" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
unset XCSLOT_MAX_WAIT PERCOLATOR_INTEGRATE_MAX_HOLD
PERCOLATOR_XCSLOT=$("$here/../checkout-xcslot.sh") || { echo "FAIL building xcslot"; exit 1; }
export PERCOLATOR_XCSLOT
cleanup() {
  local tree
  for tree in a b; do (cd "$work/$tree" 2> /dev/null && "$script" release > /dev/null 2>&1); done
  rm -rf "$work"
}
trap cleanup EXIT
failures=0
check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out" 2> /dev/null; fi
}
for tree in a b; do git init -q "$work/$tree"; done
lock() { (cd "$work/$1" && "$script" "${@:2}") > "$work/out" 2>&1; }
# The integrate pool's running / waiting counts, "R W".
pool() {
  "$PERCOLATOR_XCSLOT" status --json --pool integrate 2> /dev/null \
    | jq -r '[(.pools[0].running // [] | length), (.pools[0].waiting // [] | length)] | "\(.[0]) \(.[1])"'
}
# until_true <seconds> <command...>: polls every 0.2 s.
until_true() {
  local deadline=$((SECONDS + $1)); shift
  until "$@"; do [[ $SECONDS -lt $deadline ]] || return 1; sleep 0.2; done
}
pool_is() { [[ "$(pool)" == "$1" ]]; }

lock a acquire; check "acquire on a free queue holds the lock" $?
grep -q "integrate-lock: held" "$work/out"; check "acquire says it holds the lock" $?
lock a status; check "status: held (exit 0)" $?
pool_is "1 0"; check "one running integrate ticket" $?
lock a acquire; check "acquire again while held: exit 0" $?
pool_is "1 0"; check "acquire again adds no second ticket" $?

# A second worktree waits until the first releases.
(cd "$work/b" && exec "$script" acquire) > "$work/b-acquire" 2>&1 &
b_acquire=$!
until_true 30 pool_is "1 1"; check "the other worktree's acquire waits behind the holder" $?
lock b status; [[ $? -ne 0 ]] && grep -q "waiting" "$work/out"; check "status of a waiter: waiting (exit 1)" $?
lock a release; check "release exits 0" $?
wait "$b_acquire"; check "the waiter holds the lock once the holder releases" $?
lock a status; [[ $? -ne 0 ]]; check "status after release: not held (exit 1)" $?
lock a release; check "release without a hold exits 0" $?
lock b status; check "the former waiter holds it" $?
pool_is "1 0"; check "the waiter's ticket runs, the released one is gone" $?

# Releasing a waiter cancels its wait.
(cd "$work/a" && exec "$script" acquire) > "$work/a-acquire" 2>&1 &
a_acquire=$!
until_true 30 pool_is "1 1"; check "a waits behind b" $?
lock a release; check "release of a waiter exits 0" $?
wait "$a_acquire"; [[ $? -ne 0 ]]; check "the cancelled acquire fails" $?
until_true 10 pool_is "1 0"; check "the cancelled ticket leaves the queue" $?

# Giving up after XCSLOT_MAX_WAIT: exit 75, nothing left behind.
(cd "$work/a" && XCSLOT_MAX_WAIT=1 "$script" acquire) > "$work/out" 2>&1
[[ $? -eq 75 ]]; check "acquire gives up with 75 after XCSLOT_MAX_WAIT" $?
lock a status; [[ $? -ne 0 ]] && grep -q "not held" "$work/out"; check "after giving up: not held" $?
pool_is "1 0"; check "no ticket left by the give-up" $?

# A holder that dies (session killed) leaves no lock: the next acquire works.
state_b=$(cd "$work/b" && git rev-parse --path-format=absolute --git-path ptr-integrate)
kill -KILL -- "-$(cat "$state_b/launcher")"
until_true 10 pool_is "0 0"; check "a killed holder's ticket is swept" $?
# xcslot runs the hold in its own process group: it must notice its xcslot is gone, not sleep on forever.
no_hold() { ! pgrep -f "integrate-lock.sh hold $state_b" > /dev/null; }
until_true 10 no_hold; check "the hold under a killed holder exits" $?
lock b status; [[ $? -ne 0 ]] && grep -q "not held" "$work/out"; check "a killed holder reads as not held" $?
lock b acquire; check "acquire after a killed holder holds again" $?
lock b release; check "release" $?

# The hold is capped (a session that never releases): PERCOLATOR_INTEGRATE_MAX_HOLD.
(cd "$work/a" && PERCOLATOR_INTEGRATE_MAX_HOLD=2 "$script" acquire) > "$work/out" 2>&1; check "acquire with a 2 s cap" $?
until_true 20 pool_is "0 0"; check "the capped hold ends by itself" $?
lock a status; [[ $? -ne 0 ]]; check "a capped hold reads as not held" $?

# The hold belongs to the agent session that acquired it (PERCOLATOR_INTEGRATE_OWNER; default its nearest non-shell
# ancestor): when that session dies, the lock frees, held or still waiting.
sleep 300 & owner=$!
(cd "$work/a" && PERCOLATOR_INTEGRATE_OWNER=$owner "$script" acquire) > "$work/out" 2>&1; check "acquire for an owner" $?
kill "$owner"; wait "$owner" 2> /dev/null
until_true 10 pool_is "0 0"; check "the owner's death ends its hold" $?
lock a status; [[ $? -ne 0 ]]; check "a dead owner's hold reads as not held" $?
lock b acquire; check "b holds" $?
sleep 300 & owner=$!
(cd "$work/a" && PERCOLATOR_INTEGRATE_OWNER=$owner exec "$script" acquire) > "$work/a-acquire" 2>&1 &
a_acquire=$!
until_true 30 pool_is "1 1"; check "a waits for its owner behind b" $?
kill "$owner"; wait "$owner" 2> /dev/null
lock b release
wait "$a_acquire"; [[ $? -ne 0 ]]; check "a waiter whose owner died never reports held" $?
until_true 10 pool_is "0 0"; check "a dead owner's waiter frees the lock once admitted" $?
(cd "$work/a" && PERCOLATOR_INTEGRATE_OWNER=1 "$script" acquire) > "$work/out" 2>&1
[[ $? -eq 2 ]]; check "an owner that is no agent (launchd) is refused" $?

# wait (#906): block until a running acquire holds the lock; agents never hand-roll a status loop.
lock a wait; [[ $? -eq 75 ]] && grep -q "not held" "$work/out"; check "wait with nothing running: 75, not held" $?
lock a acquire
lock a wait; check "wait while held: exit 0" $?
grep -q "integrate-lock: held" "$work/out"; check "wait says held" $?
[[ $(wc -l < "$work/out") -eq 1 ]]; check "wait prints nothing per poll" $?
(cd "$work/b" && exec "$script" acquire) > "$work/b-acquire" 2>&1 &
b_acquire=$!
until_true 30 pool_is "1 1"; check "b waits behind a" $?
(cd "$work/b" && exec "$script" wait) > "$work/b-wait" 2>&1 &
b_wait=$!
(cd "$work/b" && XCSLOT_MAX_WAIT=1 "$script" wait) > "$work/out" 2>&1
[[ $? -eq 75 ]]; check "wait gives up with 75 after XCSLOT_MAX_WAIT" $?
lock b status; grep -q "waiting" "$work/out"; check "a timed-out wait leaves the acquire waiting" $?
lock a release
wait "$b_wait"; check "wait returns 0 once the holder releases" $?
wait "$b_acquire"; check "the acquire it attached to holds" $?
lock b release
# The acquire it waited for gives up: wait reports 75 too.
lock a acquire
(cd "$work/b" && XCSLOT_MAX_WAIT=2 exec "$script" acquire) > "$work/b-acquire" 2>&1 &
b_acquire=$!
until_true 30 pool_is "1 1"; check "b waits again" $?
(cd "$work/b" && exec "$script" wait) > "$work/out" 2>&1
[[ $? -eq 75 ]]; check "wait returns 75 when the acquire gives up" $?
wait "$b_acquire"
lock a release

# The holder's worktree goes first in the build queue (#1561); an xcslot without the option still locks.
lends() { cat "$work"/slots/v1/pools/integrate/tickets/*.json 2> /dev/null | jq -e '.lendsPriority == true' > /dev/null; }
lock a acquire
lends; check "the held lock lends its worktree priority" $?
lock a release
cat > "$work/old-xcslot" <<SH
#!/bin/sh
[ \$# -gt 0 ] || { echo "usage: xcslot run [--pool P] -- cmd" >&2; exit 64; }
for arg; do [ "\$arg" != --prioritize-worktree ] || exit 64; done
exec "$PERCOLATOR_XCSLOT" "\$@"
SH
chmod +x "$work/old-xcslot"
(cd "$work/a" && PERCOLATOR_XCSLOT="$work/old-xcslot" "$script" acquire) > "$work/out" 2>&1
check "an xcslot without --prioritize-worktree still holds the lock" $?
! lends; check "and lends nothing" $?
lock a release

# A waiter outlasts several capped holds by default (#1589); XCSLOT_MAX_WAIT still wins.
cat > "$work/env-xcslot" <<SH
#!/bin/sh
[ "\$1" != run ] || echo "\$XCSLOT_MAX_WAIT" > "$work/max-wait"
exec "$PERCOLATOR_XCSLOT" "\$@"
SH
chmod +x "$work/env-xcslot"
(cd "$work/a" && PERCOLATOR_XCSLOT="$work/env-xcslot" "$script" acquire) > "$work/out" 2>&1
[[ "$(cat "$work/max-wait")" == 3h ]]; check "acquire waits up to 3h by default" $?
lock a release
(cd "$work/a" && XCSLOT_MAX_WAIT=5m PERCOLATOR_XCSLOT="$work/env-xcslot" "$script" acquire) > "$work/out" 2>&1
[[ "$(cat "$work/max-wait")" == 5m ]]; check "XCSLOT_MAX_WAIT overrides the default" $?
lock a release

lock a bogus; [[ $? -eq 2 ]]; check "unknown command exits 2" $?

echo "integrate-lock: $failures failures"
[[ $failures -eq 0 ]]
