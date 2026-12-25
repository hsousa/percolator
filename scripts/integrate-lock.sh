#!/usr/bin/env bash
# Machine-wide integration lock for /ptr:done (#838): one worktree at a time fetches, rebases, verifies the rebase and
# pushes, so a waiter rebases once onto the final main instead of chasing every push.
#
# Usage:
#   scripts/integrate-lock.sh acquire   wait for the lock, then hold it in a background holder; exit 0 held (also when
#                                       this worktree already holds it), 75 gave up (XCSLOT_MAX_WAIT, default 3h),
#                                       1 the holder failed (its log is printed), 2 usage
#   scripts/integrate-lock.sh wait      attach to an acquire in flight, silently, until the lock is held: exit 0 held, 75 not
#                                       held (nothing running, the acquire gave up or died) or nothing after
#                                       XCSLOT_MAX_WAIT (default 3h; the acquire keeps waiting), 2 usage
#   scripts/integrate-lock.sh release   end this worktree's hold or wait; exit 0 (also with none)
#   scripts/integrate-lock.sh status    "held", "waiting" or "not held"; exit 0 only when held
#
# The lock is a ticket in xcslot pool `integrate` (budget 1, the default of any new pool): waits show in `xcslot
# status`, `xcslot history` (label `integrate`) and the daemon; a dead holder's ticket is swept like any other. The
# holder runs detached (own session: it outlives the tool shell that acquired) and ends on release, when its owner
# dies (the agent session: PERCOLATOR_INTEGRATE_OWNER, default the nearest ancestor that isn't a shell or wrapper; a
# dead owner's waiter frees the slot as soon as it is admitted), when its xcslot dies, or at
# PERCOLATOR_INTEGRATE_MAX_HOLD (default 60m: xcslot's watchdog; idle kill off, it prints nothing).
# State: `$(git rev-parse --git-path ptr-integrate)/` (per worktree): launcher (pid, = its process group), owner (pid +
# start time), held (marker while held), exit (the ticket's status), log.
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
self="$here/integrate-lock.sh"
# Well above one capped hold, so a slow holder never uses up a waiter's limit (#1589).
max_wait=${XCSLOT_MAX_WAIT:-3h}
usage() { echo "usage: integrate-lock.sh acquire|wait|release|status" >&2; exit 2; }
[[ $# -ge 1 ]] || usage
# On PATH (#1011): Percolator's shims dir holds it; a lock can't fail open, so without one acquire stops (exit 1).
xcslot=${PERCOLATOR_XCSLOT:-xcslot}
if [[ "$1" == acquire ]] && ! command -v "$xcslot" > /dev/null 2>&1; then
  echo "integrate-lock: no xcslot on PATH (Percolator sessions have it; elsewhere install the user shims from Percolator's Settings)" >&2
  exit 1
fi
# A process's start time, single-spaced (ps pads it): pid + this = never a recycled pid.
started() { ps -o lstart= -p "$1" 2> /dev/null | tr -s ' ' | sed 's/^ //; s/ $//'; }
# The owner recorded at acquire still runs (same pid, same start time).
owner_alive() {
  local pid start
  { read -r pid start < "$1/owner"; } 2> /dev/null || return 1
  [[ -n "$pid" && "$(started "$pid")" == "$start" ]]
}
# The agent session that runs this: the nearest ancestor that isn't a shell or a wrapper (rtk, env, timeout, ...).
default_owner() {
  local pid=$PPID name
  while [[ "$pid" -gt 1 ]]; do
    name=$(ps -o comm= -p "$pid" 2> /dev/null) || return 1
    name=${name##*/} name=${name#-}
    case "$name" in
      sh|bash|zsh|dash|ksh|fish|env|nohup|timeout|gtimeout|perl|rtk|xargs|time|sudo) ;;
      *) echo "$pid"; return 0 ;;
    esac
    pid=$(ps -o ppid= -p "$pid" 2> /dev/null | tr -d ' ') || return 1
  done
  return 1
}

case "$1" in
  hold) # internal: the ticket's command; holds until release removes the marker, its owner or the xcslot above it dies
    state=$2 parent=$PPID
    owner_alive "$state" || exit 0
    echo $$ > "$state/held.tmp" && mv "$state/held.tmp" "$state/held"
    while [[ -f "$state/held" ]] && kill -0 "$parent" 2> /dev/null && owner_alive "$state"; do sleep 1; done
    exit 0 ;;
  launch) # internal: detached session leader; runs the ticket and records its status
    state=$2
    echo $$ > "$state/launcher"
    rc=0
    # The holder's queued checks go first (#1561): everyone else's merge waits on them. An xcslot without the option
    # (an installed app older than this checkout) refuses it, so only when its usage names it.
    lend=()
    [[ "$("$xcslot" 2>&1 || true)" == *--prioritize-worktree* ]] && lend=(--prioritize-worktree)
    env XCSLOT_MAX_WAIT="$max_wait" XCSLOT_MAX_IDLE=0 XCSLOT_MAX_RUN="${PERCOLATOR_INTEGRATE_MAX_HOLD:-60m}" \
      "$xcslot" run --pool integrate --label integrate ${lend[@]+"${lend[@]}"} -- "$self" hold "$state" || rc=$?
    rm -f "$state/held"
    echo "$rc" > "$state/exit.tmp" && mv "$state/exit.tmp" "$state/exit"
    exit 0 ;;
  acquire|wait|release|status) ;;
  *) usage ;;
esac
[[ $# -eq 1 ]] || usage

state=$(git rev-parse --path-format=absolute --git-path ptr-integrate)
mkdir -p "$state"

# The launcher is alive: its pid still runs this script's launch (never a recycled pid).
alive() {
  local pid
  pid=$(cat "$state/launcher" 2> /dev/null) || return 1
  [[ -n "$pid" ]] && ps -o command= -p "$pid" 2> /dev/null | grep -qF "integrate-lock.sh launch"
}
held() { [[ -f "$state/held" ]] && alive; }
clear_state() { rm -f "$state/launcher" "$state/owner" "$state/held" "$state/exit" "$state/log"; }
# Waits up to $1 seconds for the launcher to end.
wait_gone() {
  local deadline=$((SECONDS + $1))
  while alive; do [[ $SECONDS -lt $deadline ]] || return 1; sleep 0.2; done
}

case "$1" in
  status)
    if held; then echo "integrate-lock: held"; exit 0; fi
    if alive; then echo "integrate-lock: waiting"; else echo "integrate-lock: not held"; fi
    exit 1 ;;
  wait)
    limit=$max_wait  # seconds, or with an s/m/h suffix (xcslot's duration syntax)
    case "$limit" in
      *h) limit=$((${limit%h} * 3600)) ;;
      *m) limit=$((${limit%m} * 60)) ;;
      *s) limit=${limit%s} ;;
    esac
    [[ "$limit" =~ ^[0-9]+$ ]] || { echo "integrate-lock: bad XCSLOT_MAX_WAIT" >&2; exit 2; }
    deadline=$((SECONDS + limit))
    while :; do
      if held; then echo "integrate-lock: held"; exit 0; fi
      alive || { echo "integrate-lock: not held"; exit 75; }
      [[ $SECONDS -lt $deadline ]] || { echo "integrate-lock: not held (waited out)"; exit 75; }
      sleep 0.5
    done ;;
  release)
    if ! alive; then clear_state; echo "integrate-lock: not held"; exit 0; fi
    if [[ -f "$state/held" ]]; then
      rm -f "$state/held"
    else
      kill -TERM -- "-$(cat "$state/launcher")" 2> /dev/null || true  # still waiting: xcslot leaves the queue
    fi
    wait_gone 15 || kill -KILL -- "-$(cat "$state/launcher")" 2> /dev/null || true
    clear_state
    echo "integrate-lock: released"
    exit 0 ;;
esac

# acquire
if held; then echo "integrate-lock: held (already)"; exit 0; fi
if alive; then
  echo "integrate-lock: already waiting, attaching"
else
  clear_state
  owner=${PERCOLATOR_INTEGRATE_OWNER:-$(default_owner || true)}
  start=""
  [[ ! "$owner" =~ ^[0-9]+$ || "$owner" -le 1 ]] || start=$(started "$owner")
  [[ -n "$start" ]] || { echo "integrate-lock: no owner process to tie the lock to (PERCOLATOR_INTEGRATE_OWNER=${owner:-})" >&2; exit 2; }
  printf '%s %s\n' "$owner" "$start" > "$state/owner"
  # fork + setsid: the holder leaves this shell's process group and session (a tool's shell ending never takes it).
  perl -MPOSIX -e 'exit 0 if fork; POSIX::setsid(); exec @ARGV or die "exec: $!\n"' "$self" launch "$state" \
    < /dev/null >> "$state/log" 2>&1
  deadline=$((SECONDS + 10))
  until [[ -s "$state/launcher" ]]; do
    [[ $SECONDS -lt $deadline ]] || { echo "integrate-lock: the holder did not start" >&2; cat "$state/log" >&2; exit 1; }
    sleep 0.1
  done
fi
printed=0
while :; do
  # The queue's wait lines, as they come.
  lines=$(wc -l < "$state/log" 2> /dev/null || echo 0)
  if [[ $lines -gt $printed ]]; then sed -n "$((printed + 1)),${lines}p" "$state/log" >&2; printed=$lines; fi
  if held; then echo "integrate-lock: held"; exit 0; fi
  if ! alive; then
    rc=$(cat "$state/exit" 2> /dev/null || echo 1)
    [[ "$rc" != 0 ]] || rc=1  # ended before it held: never a success
    echo "integrate-lock: not acquired (exit $rc)" >&2
    sed -n "$((printed + 1)),\$p" "$state/log" >&2
    clear_state
    exit "$rc"
  fi
  sleep 0.5
done
