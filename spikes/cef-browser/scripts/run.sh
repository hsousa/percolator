#!/usr/bin/env bash
# Runs the CEF spike.
#   run.sh host     start the host in the background (log: out/host.log)
#   run.sh viewer   start the viewer (log: out/viewer.log); starts the host
#                   first if none runs (PCEF_HOST=0: never; the viewer then
#                   only attaches)
#   run.sh stop     stop the viewer and the host
# Env: PCEF_URL (default: testpage/index.html), PCEF_DUMP_LAYERS=1,
#      PCEF_SOCKET (default ~/Library/Caches/percolator-spike/run/pcef.sock),
#      viewer: PCEF_HOST, PCEF_SCRIPT=resize|input (input writes out/input.json),
#      PCEF_SCRIPT_PAUSE, PCEF_SCRIPT_QUIT, PCEF_APPLY_SCALE, PCEF_LAYER_SCALE
#      (viewer/main.swift).
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
exe="$here/out/PercolatorCEFHost.app/Contents/MacOS/PercolatorCEFHost"
viewer="$here/out/CEFViewer.app/Contents/MacOS/CEFViewer"

# From this shell, never from the viewer: macOS ties an app-launched process
# to the app that launched it (LaunchServices parentASN), so a host outliving
# the viewer would mark CEFViewer as running in the background (Dock, then
# the "App Running in Background" notice). Like the daemon in the product,
# the shell is no app.
start_host() {
  [ -x "$exe" ] || "$here/scripts/build.sh" >/dev/null
  export PCEF_URL="${PCEF_URL:-file://$here/testpage/index.html}"
  nohup "$exe" >"$here/out/host.log" 2>&1 </dev/null &
  echo "host pid $! log $here/out/host.log"
}

case "${1:-}" in
  host)
    pkill -x PercolatorCEFHost || true
    start_host
    ;;
  viewer)
    [ -x "$viewer" ] || "$here/scripts/build.sh" viewer >/dev/null
    pkill -x CEFViewer || true
    if [ "${PCEF_HOST:-}" != 0 ] && ! pgrep -qx PercolatorCEFHost; then
      start_host
      export PCEF_HOST=0  # attach, retrying until the host listens
    fi
    # Through LaunchServices, so the viewer becomes the active app (a binary
    # started from a background shell is refused activation, and the text
    # system, dead keys and IME need an active app). PCEF_* go along.
    envs=()
    while IFS= read -r kv; do envs+=(--env "$kv"); done < <(env | grep '^PCEF_' || true)
    open -n "$here/out/CEFViewer.app" ${envs[@]+"${envs[@]}"}
    echo "viewer started, log $here/out/viewer.log"
    ;;
  stop)
    pkill -x CEFViewer || true
    pkill -x PercolatorCEFHost || true
    ;;
  *)
    sed -n '2,12p' "$0"  # the comment block above, not `set`
    exit 2
    ;;
esac
