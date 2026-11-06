#!/usr/bin/env bash
# Shared helpers for fingerprint.sh, probe.sh, nav.sh (dot-sourced, not run).
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
sock="${PCEF_SOCKET:-$HOME/Library/Caches/percolator-spike/run/pcef.sock}"
export PCEF_SOCKET="$sock"
msg="$here/scripts/host-msg.sh"
mkdir -p "$here/out"

# nav_to URL: http, https, file or about:blank only (the host's cdp allowlist
# is http/https/file; the plain nav message is no wider here).
nav_to() {
  local url="$1"
  case "$url" in
    http://*|https://*|file://*|about:blank) ;;
    *) echo "refusing url (http/https only): $url" >&2; return 2 ;;
  esac
  local j
  j="$(jq -cn --arg u "$url" '{t:"nav",url:$u}')"
  "$msg" -w 0.3 "$j" >/dev/null
}

# eval_value EXPRESSION [AWAIT]: prints the evaluated string value (the
# expression should yield a string, e.g. JSON.stringify(...)). AWAIT=1 awaits a
# promise. Non-zero exit with a message on exception or no reply.
eval_value() {
  local expr="$1" await="${2:-false}" id=$RANDOM req out
  [ "$await" = 1 ] && await=true
  req="$(jq -cn --argjson id "$id" --arg e "$expr" --argjson a "$await" \
    '{t:"cdp",m:{id:$id,method:"Runtime.evaluate",params:{expression:$e,returnByValue:true,awaitPromise:$a}}}')"
  out="$(PCEF_UNTIL="\"id\":$id[,}]" "$msg" -w "${EVAL_WAIT:-6}" "$req" | jq -c --argjson id "$id" 'select(.t=="cdp" and .m.id==$id)' | head -n 1)"
  if [ -z "$out" ]; then echo "no reply to Runtime.evaluate" >&2; return 1; fi
  if [ "$(printf '%s' "$out" | jq -r '.m.error != null or .m.result.exceptionDetails != null')" = true ]; then
    echo "evaluate failed: $out" >&2; return 1
  fi
  printf '%s' "$out" | jq -r '.m.result.result.value'
}

host_running() { [ -S "$sock" ] && pgrep -qx PercolatorCEFHost; }

# ensure_host: starts the host if absent; sets started=1 when this call did.
started=0
ensure_host() {
  if host_running; then return 0; fi
  PCEF_URL="${PCEF_URL:-about:blank}" "$here/scripts/run.sh" host >/dev/null
  started=1
  local i
  for i in $(seq 1 100); do
    [ -S "$sock" ] && return 0
    sleep 0.2
  done
  echo "host did not open $sock (see $here/out/host.log)" >&2
  return 1
}
