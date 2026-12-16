#!/usr/bin/env bash
# Launch the Debug app ("Percolator Dev") on a throwaway home with a sample sidebar (#894): projects and groups of every
# shape (empty, one session, many, long names, a group with an empty member) and sessions in every state (working,
# approval, question, unread, limit, stopped, missing, creating, background tasks, shared folder, worktree). Your own
# ~/.percolator-dev is untouched. Debug only: the seed is compiled out of Release.
# The top project, "transcript gallery", shows every transcript row (`TranscriptGallerySamples`).
#
# Usage:
#   scripts/demo-sidebar.sh              build Debug (queued by the shims), start a seeded daemon, open the app on it
#   scripts/demo-sidebar.sh --no-build   reuse the last Debug build
#   scripts/demo-sidebar.sh --stop       quit the demo app and daemon, remove the demo home
#
# The daemon and app run until --stop (Ctrl-C here only stops waiting). A running Debug app (any checkout) is quit
# first: never two Debug apps at once.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)
home=/tmp/percolator-demo # short: the daemon's socket path has a ~100 byte limit
bundle_id=com.butitworks.percolator.debug
pidfile="$home/demo-daemon.pid"

quit_app() {
  if osascript -e "application id \"$bundle_id\" is running" 2> /dev/null | grep -q true; then
    osascript -e "quit app id \"$bundle_id\""
    for _ in $(seq 50); do
      osascript -e "application id \"$bundle_id\" is running" | grep -q true || break
      sleep 0.2
    done
  fi
}

stop_daemon() {
  if [[ -f "$pidfile" ]]; then
    pid=$(cat "$pidfile")
    if kill -0 "$pid" 2> /dev/null; then
      kill "$pid" 2> /dev/null || true
      for _ in $(seq 50); do kill -0 "$pid" 2> /dev/null || break; sleep 0.1; done
    fi
  fi
}

if [[ "${1:-}" == --stop ]]; then
  quit_app
  stop_daemon
  rm -rf "$home"
  echo "Demo stopped, $home removed."
  exit 0
fi

if [[ "${1:-}" != --no-build ]]; then
  if command -v xcsift > /dev/null; then
    "$root/scripts/build.sh" 2>&1 | xcsift -f toon -E
  else
    "$root/scripts/build.sh"
  fi
fi

products=$(xcodebuild -project "$root/apps/mac/Percolator.xcodeproj" -scheme Percolator -configuration Debug \
  -destination 'platform=macOS' -showBuildSettings 2> /dev/null |
  awk -F' = ' '/ BUILT_PRODUCTS_DIR /{print $2; exit}')
app="$products/Percolator Dev.app"
daemon="$app/Contents/Helpers/percolatord"
[[ -d "$app" ]] || { echo "demo-sidebar.sh: built app not found at $app" >&2; exit 1; }
[[ -x "$daemon" ]] || { echo "demo-sidebar.sh: daemon not found at $daemon" >&2; exit 1; }

quit_app
stop_daemon
rm -rf "$home"
mkdir -p "$home"
PERCOLATOR_HOME="$home" PERCOLATOR_DEMO_SIDEBAR=1 nohup "$daemon" > "$home/daemon.log" 2>&1 &
echo $! > "$pidfile"

for _ in $(seq 100); do
  [[ -S "$home/daemon.sock" ]] && break
  kill -0 "$(cat "$pidfile")" 2> /dev/null || { echo "demo-sidebar.sh: daemon exited; see $home/daemon.log" >&2; exit 1; }
  sleep 0.2
done

open -n --env "PERCOLATOR_HOME=$home" "$app" --args -SkipDaemonRegistration
echo "Demo app launched on $home (daemon log: $home/daemon.log). Stop with: scripts/demo-sidebar.sh --stop"
