#!/usr/bin/env bash
# Tests for scripts/perf.sh (#626: confirmation, the UI lane it asks test.sh for, idle vs load, --trace) with a stub test.sh,
# and scripts/perf-summary.sh over a recorded `xcresulttool get test-results metrics` answer.
# Run: scripts/tests/test-perf.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
perf="$here/../perf.sh"
summary="$here/../perf-summary.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out"; fi
}

# MARK: perf-summary.sh

cat > "$work/metrics.json" << 'JSON'
[
  {"testIdentifier": "PercolatorMacUITests/RowSwitchPerfUITests/testRowSwitchLatencyMeasurement()",
   "testRuns": [{"testPlanConfiguration": {"configurationId": "1", "configurationName": "Test Scheme Action"},
     "device": {"deviceId": "x", "deviceName": "My Mac"},
     "metrics": [
       {"displayName": "Duration (session.switch)", "unitOfMeasurement": "s", "identifier": "a",
        "measurements": [0.30, 0.10, 0.20, 0.25, 0.15]},
       {"displayName": "Clock Monotonic Time", "unitOfMeasurement": "s", "identifier": "b", "measurements": []}
     ]}]},
  {"testIdentifier": "PercolatorMacUITests/TranscriptScrollPerfUITests/testScrollingOverTableHeavyAnswersHitchMeasurement()",
   "testRuns": [{"testPlanConfiguration": {"configurationId": "1", "configurationName": "Test Scheme Action"},
     "device": {"deviceId": "x", "deviceName": "My Mac"},
     "metrics": [
       {"displayName": "Hitch Time Ratio", "unitOfMeasurement": "ms per s", "identifier": "c",
        "measurements": [12.5, 3.25, 7.125, 150.4]}
     ]}]},
  {"testIdentifier": "PercolatorMacUITests/TranscriptScrollPerfUITests/testScrollingIntoAnEarlierPageHitchMeasurement()",
   "testRuns": [{"testPlanConfiguration": {"configurationId": "1", "configurationName": "Test Scheme Action"},
     "device": {"deviceId": "x", "deviceName": "My Mac"},
     "metrics": [
       {"displayName": "Hitch Time Ratio", "unitOfMeasurement": "ms per s", "identifier": "c",
        "measurements": [40, 0, 21.5, 8, 16.25]}
     ]}]}
]
JSON

"$summary" --json "$work/metrics.json" > "$work/out" 2>&1
check "summary: exits 0 with metrics" $?
grep -qx 'RowSwitchPerfUITests/testRowSwitchLatencyMeasurement  Duration (session.switch): median 0.2 s (min 0.1, max 0.3, n 5)' "$work/out"
check "summary: median, range and count of an odd series" $?
grep -qx 'TranscriptScrollPerfUITests/testScrollingOverTableHeavyAnswersHitchMeasurement  Hitch Time Ratio: median 12.5 ms per s (min 3.25, max 150, n 4)' "$work/out"
check "summary: upper median of an even series; values past 100 rounded" $?
grep -qx 'TranscriptScrollPerfUITests/testScrollingIntoAnEarlierPageHitchMeasurement  Hitch Time Ratio: median 16.25 ms per s (min 0, max 40, n 5)' "$work/out"
check "summary: a second test with the same metric gets its own line" $?
! grep -q 'Clock Monotonic' "$work/out"
check "summary: a metric without measurements is left out" $?

echo '[]' > "$work/empty.json"
"$summary" --json "$work/empty.json" > "$work/out" 2>&1
[[ $? -eq 1 ]] && grep -q 'no metrics' "$work/out"
check "summary: no metrics exits 1 and says so" $?

"$summary" > "$work/out" 2>&1
[[ $? -eq 2 ]]
check "summary: no argument is a usage error" $?

# MARK: perf.sh

cat > "$work/test.sh" << 'STUB'
#!/usr/bin/env bash
{
  echo "args $*"
  echo "env PERCOLATOR_UI=${PERCOLATOR_UI:-} ALLOW=${PERCOLATOR_ALLOW_LOCAL:-} PERF=${TEST_RUNNER_PERCOLATOR_PERF:-} LOAD=${TEST_RUNNER_PERCOLATOR_PERF_LOAD:-}"
} >> "$STUB_LOG"
# The result bundle xcodebuild would leave.
previous=
for argument in "$@"; do
  [[ "$previous" == -resultBundlePath ]] && mkdir -p "$argument"
  previous=$argument
done
# The app the test would launch: a process perf.sh --trace finds by name.
[[ -n "${STUB_APP:-}" ]] && "$STUB_APP" 2
exit "${STUB_STATUS:-0}"
STUB
cat > "$work/xctrace.sh" << 'STUB'
#!/usr/bin/env bash
echo "xctrace $*" >> "$STUB_LOG"
[[ -n "${STUB_NO_TRACE:-}" ]] && exit 0
while [[ $# -gt 0 ]]; do
  [[ "$1" == --output ]] && mkdir -p "$2"
  shift
done
# A recording that outlives the app: ends only when interrupted.
if [[ -n "${STUB_HANG:-}" ]]; then
  trap 'echo "xctrace interrupted" >> "$STUB_LOG"; exit 0' INT
  while :; do sleep 0.1; done
fi
STUB
cat > "$work/summary.sh" << 'STUB'
#!/usr/bin/env bash
echo "summary $1" >> "$STUB_LOG"
echo "the summary"
STUB
chmod +x "$work/test.sh" "$work/summary.sh" "$work/xctrace.sh"
# A symlink runs under its own name without being a new executable file (Gatekeeper scans those).
app="perfapp$$"
ln -s /bin/sleep "$work/$app"

run() { # run [env assignments...] -- [perf.sh args...]; stdin is not a terminal
  local assignments=()
  while [[ $# -gt 0 && "$1" != -- ]]; do assignments+=("$1"); shift; done
  shift
  : > "$work/log"
  env -u TEST_RUNNER_PERCOLATOR_PERF_LOAD STUB_LOG="$work/log" PERCOLATOR_PERF_TEST="$work/test.sh" \
    PERCOLATOR_PERF_SUMMARY="$work/summary.sh" PERCOLATOR_PERF_RUNS="$work/runs" \
    PERCOLATOR_PERF_XCTRACE="$work/xctrace.sh" PERCOLATOR_PERF_APP="$app" ${assignments[@]+"${assignments[@]}"} \
    "$perf" "$@" > "$work/out" 2>&1 < /dev/null
  status=$?
}

run --
[[ $status -eq 2 ]] && [[ ! -s "$work/log" ]] && grep -q 'takes over' "$work/out"
check "perf: without a terminal or --yes nothing runs" $?

run -- --yes
[[ $status -eq 0 ]]; check "perf: --yes runs" $?
grep -q -- '^args --ui ' "$work/log"; check "perf: the UI lane" $?
grep -q -- '-only-testing:PercolatorMacUITests/RowSwitchPerfUITests/testRowSwitchLatencyMeasurement' "$work/log"
check "perf: the row switch measurement" $?
grep -q -- '-only-testing:PercolatorMacUITests/RowSwitchPerfUITests/testLargeTranscriptRowSwitchLatencyMeasurement' "$work/log"
check "perf: the large transcript row switch measurement" $?
grep -q -- '-only-testing:PercolatorMacUITests/TranscriptScrollPerfUITests/testScrollingOverTableHeavyAnswersHitchMeasurement' "$work/log"
check "perf: the scroll hitch measurement" $?
grep -q -- '-only-testing:PercolatorMacUITests/TranscriptScrollPerfUITests/testScrollingIntoAnEarlierPageHitchMeasurement' "$work/log"
check "perf: the earlier-page scroll hitch measurement" $?
[[ $(grep -o -- '-only-testing:' "$work/log" | wc -l) -eq 4 ]]; check "perf: four measurements" $?
grep -q -- 'SWIFT_OPTIMIZATION_LEVEL=-O .*PERCOLATOR_PERF_BUILD=YES' "$work/log"; check "perf: an optimized build" $?
grep -q -- "-derivedDataPath $work/runs/DerivedData" "$work/log"; check "perf: its own DerivedData" $?
grep -qx 'env PERCOLATOR_UI=local ALLOW=1 PERF=1 LOAD=' "$work/log"; check "perf: idle = local lane, measuring, no load" $?
grep -q "^summary $work/runs/.*-idle.xcresult$" "$work/log"; check "perf: summarizes the idle run's bundle" $?
ls "$work/runs"/*-idle.txt > /dev/null 2>&1 && grep -q 'the summary' "$work/runs"/*-idle.txt
check "perf: keeps the summary beside the bundle" $?
! grep -q '^xctrace ' "$work/log"; check "perf: no recording without --trace" $?

rm -rf "$work/runs"
run STUB_APP="$work/$app" -- --yes --trace
[[ $status -eq 0 ]]; check "trace: runs" $?
grep -q -- '-only-testing:PercolatorMacUITests/RowSwitchPerfUITests/testLargeTranscriptRowSwitchLatencyMeasurement' "$work/log" \
  && [[ $(grep -o -- '-only-testing:' "$work/log" | wc -l) -eq 1 ]]
check "trace: only the large transcript row switch" $?
grep -qE "^xctrace record --template Time Profiler --instrument os_signpost --attach [0-9]+ --output $work/runs/.*-idle\.trace --no-prompt$" "$work/log"
check "trace: records the launched app with Time Profiler and signposts, beside the bundle" $?
grep -q "^== trace: $work/runs/.*-idle\.trace$" "$work/out"; check "trace: names the trace" $?
grep -q '^summary ' "$work/log"; check "trace: still summarizes" $?

run -- --yes --trace
[[ $status -eq 1 ]] && grep -q 'never started' "$work/out" && ! grep -q '^xctrace ' "$work/log"
check "trace: an app that never starts records nothing and fails the run" $?

run STUB_APP="$work/$app" STUB_NO_TRACE=1 -- --yes --trace
[[ $status -eq 1 ]] && grep -q 'xctrace saved none' "$work/out"
check "trace: a recording that saves nothing fails the run" $?

run STUB_APP="$work/$app" STUB_HANG=1 PERCOLATOR_PERF_TRACE_GRACE=1 -- --yes --trace
[[ $status -eq 0 ]] && grep -q '^xctrace interrupted$' "$work/log" && grep -q '^== trace: ' "$work/out"
check "trace: a recording still running past the grace is interrupted and its trace kept" $?

run STUB_APP="$work/$app" STUB_STATUS=65 -- --yes --trace
[[ $status -eq 65 ]]; check "trace: a failed run exits with the run's status" $?

run -- --yes --load
grep -qx 'env PERCOLATOR_UI=local ALLOW=1 PERF=1 LOAD=1' "$work/log"; check "perf: --load turns the load on" $?
grep -q "^summary $work/runs/.*-load.xcresult$" "$work/log"; check "perf: names the run load" $?

run STUB_STATUS=65 -- --yes
[[ $status -eq 65 ]] && grep -q '^summary ' "$work/log"
check "perf: a failed run still summarizes, and exits with the run's status" $?

# #798 (scripts/retention.sh): the newest PERCOLATOR_PERF_KEEP runs keep their bundle and trace; summaries stay.
seed_runs() {
  rm -rf "$work/runs"
  mkdir -p "$work/runs/DerivedData"
  # Only every other run was a --trace run: the oldest (stale) ones have no trace to remove.
  for n in 1 2 3 4 5 6; do
    mkdir "$work/runs/2026010$n-101010-idle.xcresult"
    touch "$work/runs/2026010$n-101010-idle.txt"
    [[ $((n % 2)) -eq 1 ]] && continue
    mkdir "$work/runs/2026010$n-101010-idle.trace"
    touch "$work/runs/2026010$n-101010-idle.trace.log"
  done
}
seed_runs
run -- --yes
[[ $status -eq 0 && $(ls -d "$work/runs"/*.xcresult | wc -l) -eq 5 && $(ls -d "$work/runs"/*.trace | wc -l) -eq 2 \
  && $(ls "$work/runs"/*.trace.log | wc -l) -eq 2 ]] && ! ls "$work/runs"/2026010[12]-* 2> /dev/null | grep -qv '\.txt$' \
  && ls -d "$work/runs"/2026*-idle.xcresult | tail -1 | grep -qv '/20260106-'
check "retention: the newest 5 runs (this one included) keep bundle, trace and trace log" $?
[[ $(ls "$work/runs"/*.txt | wc -l) -eq 7 && -d "$work/runs/DerivedData" ]]
check "retention: every summary and the DerivedData stay" $?

seed_runs
run STUB_STATUS=65 PERCOLATOR_PERF_KEEP=1 -- --yes
[[ $status -eq 65 && $(ls -d "$work/runs"/*.xcresult | wc -l) -eq 1 ]] && ! ls "$work/runs"/202601*.xcresult > /dev/null 2>&1
check "retention: a failed run still prunes (PERCOLATOR_PERF_KEEP=1 keeps its own bundle)" $?

seed_runs
run PERCOLATOR_PERF_KEEP=0 -- --yes
[[ $status -eq 2 && ! -s "$work/log" && $(ls -d "$work/runs"/*.xcresult | wc -l) -eq 6 ]] && grep -q "PERCOLATOR_PERF_KEEP='0' is not a count" "$work/out"
check "retention: a bad PERCOLATOR_PERF_KEEP runs and removes nothing" $?

run -- --yes --fast
[[ $status -eq 2 ]] && [[ ! -s "$work/log" ]]; check "perf: an unknown argument runs nothing" $?

if [[ $failures -gt 0 ]]; then
  echo "$failures failed"
  exit 1
fi
echo "all passed"
