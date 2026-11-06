#!/usr/bin/env bash
# Locked-screen / display-asleep run of the host under a LaunchAgent.
#   lockrun.sh template   print the path of the filled plist (out/lock-agent.plist)
#   lockrun.sh install    write ~/Library/LaunchAgents/dev.percolator.cef-spike.plist
#   lockrun.sh start      launchctl bootstrap it (then lock/sleep as printed)
#   lockrun.sh stop       bootout this one agent and remove its plist
#   lockrun.sh report [asleep]   analyse the counter log (PASS/FAIL vs the plan threshold)
# Env: PCEF_COUNTER_LOG (default ~/Library/Caches/percolator-spike/lock.log).
# Only dev.percolator.cef-spike is ever touched.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
label="dev.percolator.cef-spike"
plist="$HOME/Library/LaunchAgents/$label.plist"
tmpl="$here/launchd/$label.plist.template"
host="$here/out/PercolatorCEFHost.app/Contents/MacOS/PercolatorCEFHost"
clog="${PCEF_COUNTER_LOG:-$HOME/Library/Caches/percolator-spike/lock.log}"
uid_="$(id -u)"

fill() {  # fill <dest>
  [ -f "$tmpl" ] || { echo "missing $tmpl" >&2; exit 1; }
  mkdir -p "$here/out"
  sed -e "s|__HOST__|$host|g" \
      -e "s|__URL__|file://$here/testpage/index.html|g" \
      -e "s|__COUNTER_LOG__|$clog|g" \
      -e "s|__OUT__|$here/out|g" "$tmpl" >"$1"
  plutil -lint "$1" >/dev/null
}

case "${1:-}" in
  template)
    fill "$here/out/lock-agent.plist"
    echo "$here/out/lock-agent.plist"
    ;;
  install)
    [ -x "$host" ] || { echo "host not built: run scripts/build.sh first" >&2; exit 1; }
    mkdir -p "$HOME/Library/LaunchAgents"
    fill "$plist"
    echo "installed $plist"
    ;;
  start)
    if [ ! -f "$plist" ]; then
      echo "plist missing: $plist" >&2
      echo "run: scripts/lockrun.sh install" >&2
      exit 1
    fi
    pkill -x PercolatorCEFHost || true  # a leftover host would hold the socket
    launchctl bootout "gui/$uid_/$label" 2>/dev/null || true
    launchctl bootstrap "gui/$uid_" "$plist"
    cat <<EOF
started $label (the host quits by itself after 60 s).
Next, right now:
  1. Lock the screen: Ctrl-Cmd-Q   (display-asleep run: run 'pmset displaysleepnow' instead)
  2. Wait 90 s, then unlock (touch the trackpad / key, then password).
  3. scripts/lockrun.sh report
  4. scripts/lockrun.sh stop
EOF
    ;;
  stop)
    launchctl bootout "gui/$uid_/$label" 2>/dev/null || true
    rm -f "$plist"
    echo "stopped $label, plist removed"
    ;;
  report)
    [ -s "$clog" ] || { echo "no counter log at $clog" >&2; exit 1; }
    # `report asleep`: display-asleep run; the session is not marked locked
    # then, so every tick counts as a qualifying tick (the person attests the
    # display was asleep for the run).
    awk -v asleep="$([ "${2:-}" = asleep ] && echo 1 || echo 0)" '
      { for (i = 1; i <= NF; i++) { split($i, kv, "="); v[kv[1]] = kv[2] }
        n++; t[n] = v["t"] + 0; f[n] = v["frames"] + 0; lk[n] = asleep ? 1 : v["locked"] + 0; cs[n] = v["console"] }
      END {
        locked = 0; nd = 0; ld = 0; stale = 0; first = 0
        for (i = 1; i <= n; i++) {
          if (lk[i]) locked++
          if (f[i] < 0) { stale++; continue }
          if (!first) { first = i; prev = i; continue }
          dt = t[i] - t[prev]; if (dt <= 0) { prev = i; continue }
          d = (f[i] - f[prev]) / dt
          all += d; nd++
          if (nd == 1 || d < mn) mn = d
          if (nd == 1 || d > mx) mx = d
          if (lk[i] && lk[prev]) { lsum += d; ld++ }
          prev = i
        }
        printf "ticks: %d (stale/no answer: %d)\n", n, stale
        printf "ticks with locked=true: %d\n", locked
        if (nd) {
          printf "frames/s average, whole run: %.1f over %d intervals\n", all / nd, nd
          printf "frames/s min / max per interval: %.1f / %.1f\n", mn, mx
        } else print "no usable intervals"
        if (ld) printf "frames/s average, locked intervals only: %.1f over %d intervals\n", lsum / ld, ld
        else print "frames/s average, locked intervals only: n/a (no locked ticks)"
        thr = "threshold: >= 30 frames/s average over >= 50 ticks with the session locked/display asleep"
        if (locked == 0) {
          printf "FAIL: no locked ticks (the run was not under a locked session; display-asleep alone shows locked=0 only if the lock did not engage, check the run). %s\n", thr
        } else if (locked < 50) {
          printf "FAIL: only %d locked ticks (< 50). %s\n", locked, thr
        } else if (ld && lsum / ld >= 30) {
          printf "PASS: locked average %.1f frames/s over %d locked intervals (%d locked ticks)\n", lsum / ld, ld, locked
        } else {
          printf "FAIL: locked average %.1f frames/s. %s\n", ld ? lsum / ld : 0, thr
        }
      }' "$clog"
    ;;
  *)
    sed -n '2,9p' "$0"
    exit 2
    ;;
esac
