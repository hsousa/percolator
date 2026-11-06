#!/usr/bin/env bash
# Screencast → H.264 measurement, headless: the host only (no viewer, no
# window on screen), driven over its socket with nc. One host runs the whole
# timeline:
#   1. testpage/index.html (animates every frame) in a 732x512.5 pt tab
#      (1464x1025 px at 2x): CDP allowlist checks, 5 s with no cast
#      (baseline), then cast 1 + 30 s with a keyframe request half way.
#   2. restart race: `cast off` and `cast on` in one write (no gap), the new
#      cast ("race") runs 6 s. Its stream and summary must be its own.
#   3. same page resized to 1000x700 pt (2000x1400 px): cast 1 + 30 s.
#   4. testpage/still.html at 1000x700 pt: cast 1 + 10 s.
#   5. drop race: index.html at 732x512 pt, cast "drop1" 3 s, the client is
#      killed (the host stops the cast), a new client connects at once and
#      casts "drop2" for 6 s.
# The host leaves the first cast second out of its summary; the ps CPU
# window is the same 30 / 10 s. Then every stream is decode-checked with
# ffprobe/ffmpeg (if installed) and the CDP and restart checks print
# PASS/FAIL (exit 1 on any FAIL).
# Output: out/cast.json (all runs), out/cast-<label>.{h264,json} (Annex B
# stream + host summary), out/cast.h264 (= the 1464x1025 run), out/host.log.
# Env: PCEF_CAST_BITRATE (bits/s, default 4000000), PCEF_BENCH_SECS (30).
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
out="$here/out"
exe="$here/out/PercolatorCEFHost.app/Contents/MacOS/PercolatorCEFHost"
sock="${PCEF_SOCKET:-$HOME/Library/Caches/percolator-spike/run/pcef.sock}"
secs="${PCEF_BENCH_SECS:-30}"
[ -x "$exe" ] || "$here/scripts/build.sh" >/dev/null
command -v nc >/dev/null || { echo "BLOCKED: nc missing"; exit 1; }
command -v jq >/dev/null || { echo "BLOCKED: jq missing"; exit 1; }
if [ ! -x "$out/onscreen" ] || [ "$here/tools/onscreen.m" -nt "$out/onscreen" ]; then
  clang -fobjc-arc -O2 -framework Foundation -framework CoreGraphics "$here/tools/onscreen.m" -o "$out/onscreen"
fi

"$here/scripts/run.sh" stop
sleep 1
rm -f "$out"/cast-*.h264 "$out"/cast-*.json "$out"/cast-cpu-*.txt "$out"/cast-*.probe-err.txt "$out"/cast-win-*.json \
  "$out/cast.json" "$out/cast.h264" "$sock"

# CPU seconds (user+sys) of the host and each of its helpers.
snap() { # file
  ps -A -o pid=,time=,command= | awk '
    /PercolatorCEFHost/ && !/awk/ {
      n = split($2, t, ":"); s = 0
      for (i = 1; i <= n; i++) s = s * 60 + t[i]
      role = "host"
      if ($0 ~ /--type=gpu-process/) role = "gpu"
      else if ($0 ~ /--type=renderer/) role = "renderer"
      else if ($0 ~ /--type=utility.*NetworkService/) role = "network"
      else if ($0 ~ /--type=/) role = "utility"
      print $1, s, role
    }' > "$1"
}
# % of one core per role between two snapshots, as JSON.
cpu_json() { # before after seconds
  awk -v secs="$3" '
    NR == FNR { before[$1] = $2; next }
    { d = $2 - (($1 in before) ? before[$1] : 0); r[$3] += d; tot += d }
    END {
      printf "{"
      for (k in r) printf "\"%s\":%.1f,", k, r[k] / secs * 100
      printf "\"total\":%.1f,\"seconds\":%s}\n", tot / secs * 100, secs
    }' "$1" "$2"
}

PCEF_CAST_DIR="$out" nohup "$exe" >"$out/host.log" 2>&1 </dev/null &
host=$!
# Ctrl-C, a kill or a failure never leaves the host (or the writers) running.
trap 'pkill -P $$ 2>/dev/null || true; "$here/scripts/run.sh" stop' EXIT
trap 'exit 143' INT TERM
echo "host pid $host (headless, log $out/host.log)"
for _ in $(seq 150); do [ -S "$sock" ] && break; sleep 0.1; done
[ -S "$sock" ] || { echo "no socket at $sock"; exit 1; }

page="file://$here/testpage/index.html"
still="file://$here/testpage/still.html"
c="$out/cast-cpu"
# Each client runs in the background and is waited on, so a signal to this
# script is handled at once (bash defers traps while a foreground pipeline
# runs).
{
  echo "{\"t\":\"create\",\"url\":\"$page\",\"w\":732,\"h\":512.5}"
  sleep 4
  # CDP: a round trip (reply under the client's id), the host's reserved
  # methods, and the allowlist (cdpCall in host.mm): ids 7, 14 must answer
  # with a result, the rest with an error.
  echo '{"t":"cdp","m":{"id":7,"method":"Runtime.evaluate","params":{"expression":"innerWidth+\"x\"+innerHeight+\" dpr \"+devicePixelRatio","returnByValue":true}}}'
  echo '{"t":"cdp","m":{"id":8,"method":"Page.stopScreencast"}}'
  echo '{"t":"cdp","m":{"id":9,"method":"No.such"}}'
  echo '{"t":"cdp","m":{"id":10,"method":"Storage.getCookies"}}'
  echo '{"t":"cdp","m":{"id":11,"method":"Target.attachToTarget","params":{"targetId":"x","flatten":true}}}'
  echo '{"t":"cdp","m":{"id":12,"method":"Runtime.evaluate","params":{"expression":"1"},"sessionId":"x"}}'
  echo '{"t":"cdp","m":{"id":13,"method":"Page.navigate","params":{"url":"javascript:void(0)"}}}'
  echo '{"t":"cdp","m":{"id":14,"method":"DOM.getDocument","params":{"depth":0}}}'
  echo '{"t":"cdp","m":{"id":15,"method":"Network.getAllCookies"}}'
  echo '{"t":"cdp","m":{"id":16,"method":"DOM.setFileInputFiles","params":{"files":["/etc/hosts"],"nodeId":1}}}'
  # JS dialogs: answered by the host, never a native window, the page
  # keeps running (ids 17-19). Only against a host that logs its handler:
  # an older one would put a real dialog on the screen.
  "$out/onscreen" >"$out/cast-win-0.json"
  if grep -q 'js dialogs: answered by the host' "$out/host.log"; then
    echo '{"t":"cdp","m":{"id":17,"method":"Runtime.evaluate","params":{"expression":"alert(1); var c = confirm(\"x\"); var p = prompt(\"y\", \"d\"); JSON.stringify([c, p])","returnByValue":true}}}'
    echo '{"t":"cdp","m":{"id":18,"method":"Runtime.evaluate","params":{"expression":"window.__counter()","returnByValue":true}}}'
    sleep 1
    "$out/onscreen" >"$out/cast-win-1.json"
    echo '{"t":"cdp","m":{"id":19,"method":"Runtime.evaluate","params":{"expression":"window.__counter()","returnByValue":true}}}'
  fi
  snap "$c-base-0.txt"; sleep 5; snap "$c-base-1.txt"

  echo '{"t":"cast","on":true,"maxw":1464,"maxh":1025,"label":"1464x1025"}'
  sleep 1; snap "$c-1464x1025-0.txt"
  sleep $((secs / 2)); echo '{"t":"keyframe"}'
  # PCEF_BENCH_SAMPLE=1: where the host's CPU goes (perturbs this run's numbers).
  [ "${PCEF_BENCH_SAMPLE:-}" = 1 ] && sample "$host" 5 -mayDie -file "$out/cast-sample-1464x1025.txt" >/dev/null 2>&1
  sleep $((secs - secs / 2))
  snap "$c-1464x1025-1.txt"
  # Restart race: both lines arrive in one read, so the new cast starts
  # before anything queued by the stop runs.
  printf '%s\n%s\n' '{"t":"cast","on":false}' '{"t":"cast","on":true,"maxw":1464,"maxh":1025,"label":"race"}'
  sleep 7
  echo '{"t":"cast","on":false}'
  sleep 1

  echo '{"t":"geom","w":1000,"h":700}'
  sleep 2
  echo '{"t":"cast","on":true,"maxw":2000,"maxh":1400,"label":"2000x1400"}'
  sleep 1; snap "$c-2000x1400-0.txt"
  sleep "$secs"
  snap "$c-2000x1400-1.txt"
  echo '{"t":"cast","on":false}'
  sleep 1

  echo "{\"t\":\"nav\",\"url\":\"$still\"}"
  sleep 3
  echo '{"t":"cast","on":true,"maxw":2000,"maxh":1400,"label":"still"}'
  sleep 1; snap "$c-still-0.txt"
  sleep 10
  snap "$c-still-1.txt"
  echo '{"t":"cast","on":false}'
  sleep 1

  echo '{"t":"geom","w":732,"h":512}'
  echo "{\"t\":\"nav\",\"url\":\"$page\"}"
  sleep 3
  echo '{"t":"cast","on":true,"maxw":1464,"maxh":1024,"label":"drop1"}'
  sleep 3
  # Drop this client mid-cast (nc is this script's child).
  pkill -x -P $$ nc || true
} | nc -U "$sock" >"$out/cast-client.log" &
wait $! || true
# Reconnect at once and cast again: the dropped cast's teardown must not
# touch this one.
{
  echo '{"t":"cast","on":true,"maxw":1464,"maxh":1024,"label":"drop2"}'
  sleep 7
  echo '{"t":"cast","on":false}'
  sleep 1
  kill -TERM "$host" 2>/dev/null || true  # closes the socket: nc exits
} | nc -U "$sock" >"$out/cast-client2.log" &
wait $! || true

for _ in $(seq 100); do kill -0 "$host" 2>/dev/null || break; sleep 0.1; done
"$here/scripts/run.sh" stop

# Decode check: every frame decodes, as many as were written.
check() { # label
  local f="$out/cast-$1.h264"
  if ! command -v ffprobe >/dev/null; then echo '{"tool":"none"}'; return; fi
  if [ ! -s "$f" ]; then echo '{"tool":"ffprobe/ffmpeg","nb_read_frames":"0","ffmpeg_error_lines":0,"ffprobe_error_lines":0,"empty":true}'; return; fi
  local probe errs n
  probe="$(ffprobe -v error -count_frames -select_streams v:0 \
    -show_entries stream=codec_name,profile,width,height,nb_read_frames -of json "$f" 2>"$out/cast-$1.probe-err.txt")"
  errs="$(ffmpeg -v error -i "$f" -f null - 2>&1 | wc -l | tr -d ' ')"
  n="$(wc -l <"$out/cast-$1.probe-err.txt" | tr -d ' ')"
  echo "$probe" | jq -c --argjson errs "$errs" --argjson perr "$n" \
    '.streams[0] + {tool: "ffprobe/ffmpeg", ffmpeg_error_lines: $errs, ffprobe_error_lines: $perr}'
}

runs=()
for l in 1464x1025 race 2000x1400 still drop1 drop2; do
  j="$out/cast-$l.json"
  [ -f "$j" ] || { echo "missing $j"; continue; }
  cpu=null
  if [ -f "$c-$l-0.txt" ]; then
    cpu="$(cpu_json "$c-$l-0.txt" "$c-$l-1.txt" "$([ $l = still ] && echo 10 || echo "$secs")")"
  fi
  dec="$(check "$l")"
  runs+=("$(jq -c --argjson cpu "$cpu" --argjson dec "$dec" \
    '. + {ps_cpu_pct_one_core: $cpu, decode_check: $dec} | del(.per_second) + {per_second: .per_second}' "$j")")
done
base="$(cpu_json "$c-base-0.txt" "$c-base-1.txt" 5)"
printf '%s\n' "${runs[@]}" | jq -s --argjson base "$base" --arg date "$(date -u +%FT%TZ)" \
  --arg model "$(sysctl -n hw.model)" --arg os "$(sw_vers -productVersion)" \
  '{date: $date, model: $model, macos: $os, baseline_animating_no_cast_ps_cpu_pct: $base, runs: .}' >"$out/cast.json"
[ -f "$out/cast-1464x1025.h264" ] && cp "$out/cast-1464x1025.h264" "$out/cast.h264"
jq -c '.runs[] | {label, frame_size, encoded_size, captured_fps, delivered_fps, jpeg_bytes_avg, decode_ms_avg, decode_errors,
  f2pb_ms_p50, f2pb_ms_p99, encode_ms_avg, bitrate_kbps, cpu_pct_one_core, ps: .ps_cpu_pct_one_core, seconds,
  stream_frames, decoded: .decode_check.nb_read_frames, errs: .decode_check.ffmpeg_error_lines}' "$out/cast.json"
echo "baseline (animating, no cast): $base"
echo "cdp replies:"
grep -E '"t":"cdp".*"id":(7|8|9|1[0-9])[,}]' "$out/cast-client.log" | cut -c1-200 || echo "  none"
echo "cdp events forwarded: $(grep -c '"t":"cdp".*"method"' "$out/cast-client.log" || true)"

fail=0
verdict() { # name ok(0/1)
  if [ "$2" = 1 ]; then echo "PASS $1"; else echo "FAIL $1"; fail=1; fi
}
reply() { # id → the reply's m
  grep "\"id\":$1[,}]" "$out/cast-client.log" | head -1 | jq -c '.m' 2>/dev/null || echo null
}
for id in 7 14; do
  verdict "cdp $id allowed" "$(reply $id | jq -r 'if has("result") then 1 else 0 end')"
done
verdict "cdp 8 reserved" "$(reply 8 | jq -r 'if .error.message == "reserved by the host" then 1 else 0 end')"
for id in 9 10 11 15 16; do
  verdict "cdp $id denied" "$(reply $id | jq -r 'if .error.code == -32601 and .error.message == "method not allowed" then 1 else 0 end')"
done
verdict "cdp 12 sessionId denied" "$(reply 12 | jq -r 'if .error.code == -32601 and (.error.message | test("sessionId")) then 1 else 0 end')"
verdict "cdp 13 scheme denied" "$(reply 13 | jq -r 'if .error and (.error.message | test("scheme")) then 1 else 0 end')"
verdict "dialogs answered" "$(reply 17 | jq -r 'if .result.result.value == "[false,null]" then 1 else 0 end')"
verdict "page runs after dialogs" "$(jq -rn --argjson a "$(reply 18)" --argjson b "$(reply 19)" \
  'if ($b.result.result.value // 0) > ($a.result.result.value // 0) and ($a.result.result.value // 0) > 0 then 1 else 0 end')"
verdict "dialogs logged" "$([ "$(grep -c 'dialog {type=' "$out/host.log" || true)" = 3 ] && echo 1 || echo 0)"
verdict "dialogs forwarded" "$([ "$(grep -c '"t":"dialog"' "$out/cast-client.log" || true)" = 3 ] && echo 1 || echo 0)"
verdict "no native window" "$(jq -rn --slurpfile a "$out/cast-win-0.json" --slurpfile b "$out/cast-win-1.json" \
  'if $a[0].windows == $b[0].windows then 1 else 0 end' 2>/dev/null || echo 0)"
echo "host on-screen windows before/after dialogs: $(cat "$out/cast-win-0.json" "$out/cast-win-1.json" 2>/dev/null | tr '\n' ' ')"
# A restarted cast: own file, decodes clean, all its frames; its summary
# covers only its own seconds and frames.
for l in 1464x1025 race drop1 drop2; do
  ok="$(jq -r --arg l "$l" --argjson secs "$secs" '
    [.runs[] | select(.label == $l)] | if length != 1 then 0 else .[0] |
      (if $l == "1464x1025" then $secs else if $l == "drop1" then 3 else 6 end end) as $want |
      if (.stream_frames > 30) and ((.decode_check.nb_read_frames | tonumber) == .stream_frames)
         and .decode_check.ffmpeg_error_lines == 0 and .decode_check.ffprobe_error_lines == 0
         and (.decode_errors // 0) == 0
         and .seconds <= $want + 1 and .frames_encoded <= (.seconds + 1) * 61
         and .stream_frames <= ($want + 2) * 61 then 1 else 0 end end' "$out/cast.json")"
  verdict "cast $l intact" "$ok"
done
echo "wrote $out/cast.json"
exit "$fail"
