#!/usr/bin/env bash
# Probes a page with the host's profile and records what came back.
#   probe.sh <http(s) url> [wait-seconds, default 4]
# Writes out/probe-<timestamp>.json. Refuses to probe a host again within 60 s
# (out/probe-last.txt) unless PCEF_PROBE_FORCE=1. PCEF_PROBE_ALLOW_LOCAL=1
# also accepts file:// and about:blank (for local testing only).
set -euo pipefail
. "$(dirname "$0")/lib.sh"
url="${1:-}"
wait_s="${2:-4}"
case "$url" in
  http://*|https://*) ;;
  file://*|about:blank)
    [ "${PCEF_PROBE_ALLOW_LOCAL:-}" = 1 ] || { echo "http/https only (PCEF_PROBE_ALLOW_LOCAL=1 for local)" >&2; exit 2; } ;;
  *) echo "usage: probe.sh <http(s) url> [wait-seconds]" >&2; exit 2 ;;
esac
case "$wait_s" in ''|*[!0-9]*) echo "wait-seconds must be an integer" >&2; exit 2 ;; esac

echo "WARNING: repeated automated loads of a signed-in site can get the account flagged or banned. Few probes, minutes apart."

pk="$(printf '%s' "$url" | sed -E 's#^[a-z]+://([^/]*).*#\1#')"
[ "$pk" = "$url" ] && pk=local
[ -n "$pk" ] || pk=local
last="$here/out/probe-last.txt"
now="$(date +%s)"
if [ "${PCEF_PROBE_FORCE:-}" != 1 ] && [ -f "$last" ]; then
  prev="$(awk -v h="$pk" '$1 == h { t = $2 } END { print t }' "$last")"
  if [ -n "$prev" ] && [ $((now - prev)) -lt 60 ]; then
    echo "refusing: $pk was probed $((now - prev)) s ago (min 60 s; PCEF_PROBE_FORCE=1 overrides)" >&2
    exit 4
  fi
fi

host_running || { echo "no host running (scripts/run.sh host)" >&2; exit 3; }
{ grep -v "^$pk " "$last" 2>/dev/null || true; echo "$pk $now"; } >"$last.tmp"
mv "$last.tmp" "$last"

nav_to "$url"
sleep "$wait_s"
page="$(eval_value 'JSON.stringify({href: location.href, title: document.title, text: (document.body ? document.body.innerText : "").replace(/\s+/g, " ").trim().slice(0, 400)})')"

stamp="$(date +%Y%m%d-%H%M%S)"
outf="$here/out/probe-$stamp.json"
printf '%s' "$page" | jq --arg req "$url" '
  . as $p
  | ($p.href | ascii_downcase) as $u
  | (($p.title + " " + $p.text) | ascii_downcase) as $t
  | {requestedUrl: $req, finalUrl: $p.href, title: $p.title, text: $p.text,
     looksLikeLogin: (($u | test("login|signin|sign-in|authwall")) or ($t | test("sign in"))),
     looksLikeChallenge: (($u | test("checkpoint|captcha|challenge")) or ($t | test("captcha|challenge|verify you|unusual activity")))}' >"$outf"
echo "wrote $outf"
jq -r '"final: \(.finalUrl)\ntitle: \(.title)\nlogin: \(.looksLikeLogin)  challenge: \(.looksLikeChallenge)\ntext: \(.text[0:120])"' "$outf"
