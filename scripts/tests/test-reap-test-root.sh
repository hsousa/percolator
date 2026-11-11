#!/usr/bin/env bash
# Tests scripts/reap-test-root.sh (#462): processes under a run's temp root (by argv or cwd) and their process groups are
# SIGKILLed, the root removed, nothing else touched; roots that aren't /tmp/pt-XXXXXX are refused.
# Run: scripts/tests/test-reap-test-root.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
reap="$here/../reap-test-root.sh"
failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
# Runs "$@" in a new process group, in the background; prints its pid.
grouped() { perl -MPOSIX -e 'POSIX::setpgid(0, 0); exec @ARGV' -- "$@" < /dev/null > /dev/null 2>&1 & echo $!; }
alive() { kill -0 "$1" 2> /dev/null; }
gone_within() { # pid seconds
  local i
  for ((i = 0; i < $2 * 10; i++)); do alive "$1" || return 0; sleep 0.1; done
  return 1
}

for bad in "" / /tmp /tmp/pt- /tmp/pt-abc /tmp/other-abcdef "/tmp/pt-abcdef/x" "/Users/pt-abcdef"; do
  "$reap" "$bad" 2> /dev/null
  [[ $? -eq 2 ]] || fail "refuses '$bad'"
done

root=$(mktemp -d /tmp/pt-XXXXXX)
other=$(mktemp -d /tmp/other-XXXXXX)
trap 'rm -rf "$root" "$other"' EXIT
mkdir -p "$root/fixture"
printf '%s\n' '#!/bin/sh' "trap '' TERM" 'sleep 600 & echo $! > "$0.child"' 'while :; do sleep 0.1; done' > "$root/fixture/run"
chmod +x "$root/fixture/run"
# What a killed test leaves from testing write failures: a read-only directory, an immutable file.
mkdir -p "$root/readonly/inner" && touch "$root/readonly/inner/file" && chmod 500 "$root/readonly/inner"
touch "$root/locked" && chflags uchg "$root/locked"

by_argv=$(grouped "$root/fixture/run")
by_cwd=$(cd "$root" && grouped /bin/sleep 600)
bystander=$(cd "$other" && grouped /bin/sleep 600)
for ((i = 0; i < 50; i++)); do [[ -s "$root/fixture/run.child" ]] && break; sleep 0.1; done
child=$(cat "$root/fixture/run.child" 2> /dev/null)
[[ -n "$child" ]] || fail "the fixture's child started"

"$reap" "$root" || fail "reap exit $?"
gone_within "$by_argv" 5 || fail "a TERM-ignoring process whose argv is under the root is killed"
[[ -z "$child" ]] || gone_within "$child" 5 || fail "its child (same group, argv elsewhere) is killed"
gone_within "$by_cwd" 5 || fail "a process whose cwd is in the root is killed"
alive "$bystander" || fail "a process elsewhere is left alone"
[[ ! -e "$root" ]] || fail "the root is removed"
kill -KILL "$bystander" 2> /dev/null

# The /private spelling is the same root.
root=$(mktemp -d /tmp/pt-XXXXXX)
"$reap" "/private$root" || fail "reap of the /private spelling"
[[ ! -e "$root" ]] || fail "the /private spelling removes the root"

if [[ $failures -eq 0 ]]; then echo "test-reap-test-root: all passed"; else echo "test-reap-test-root: $failures failed" >&2; exit 1; fi
