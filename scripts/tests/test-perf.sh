#!/usr/bin/env bash
# Tests for scripts/perf.sh (#626: confirmation, the UI lane it asks test.sh for, idle vs load) with a stub test.sh,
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
     ]}]}
]
JSON

"$summary" --json "$work/metrics.json" > "$work/out" 2>&1
check "summary: exits 0 with metrics" $?
grep -qx 'RowSwitchPerfUITests/testRowSwitchLatencyMeasurement  Duration (session.switch): median 0.2 s (min 0.1, max 0.3, n 5)' "$work/out"
check "summary: median, range and count of an odd series" $?
grep -qx 'TranscriptScrollPerfUITests/testScrollingOverTableHeavyAnswersHitchMeasurement  Hitch Time Ratio: median 12.5 ms per s (min 3.25, max 150, n 4)' "$work/out"
check "summary: upper median of an even series; values past 100 rounded" $?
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
exit "${STUB_STATUS:-0}"
STUB
cat > "$work/summary.sh" << 'STUB'
#!/usr/bin/env bash
echo "summary $1" >> "$STUB_LOG"
echo "the summary"
STUB
chmod +x "$work/test.sh" "$work/summary.sh"

run() { # run [env assignments...] -- [perf.sh args...]; stdin is not a terminal
  local assignments=()
  while [[ $# -gt 0 && "$1" != -- ]]; do assignments+=("$1"); shift; done
  shift
  : > "$work/log"
  env -u TEST_RUNNER_PERCOLATOR_PERF_LOAD STUB_LOG="$work/log" PERCOLATOR_PERF_TEST="$work/test.sh" \
    PERCOLATOR_PERF_SUMMARY="$work/summary.sh" PERCOLATOR_PERF_RUNS="$work/runs" ${assignments[@]+"${assignments[@]}"} \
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
grep -q -- 'SWIFT_OPTIMIZATION_LEVEL=-O .*PERCOLATOR_PERF_BUILD=YES' "$work/log"; check "perf: an optimized build" $?
grep -q -- "-derivedDataPath $work/runs/DerivedData" "$work/log"; check "perf: its own DerivedData" $?
grep -qx 'env PERCOLATOR_UI=local ALLOW=1 PERF=1 LOAD=' "$work/log"; check "perf: idle = local lane, measuring, no load" $?
grep -q "^summary $work/runs/.*-idle.xcresult$" "$work/log"; check "perf: summarizes the idle run's bundle" $?
ls "$work/runs"/*-idle.txt > /dev/null 2>&1 && grep -q 'the summary' "$work/runs"/*-idle.txt
check "perf: keeps the summary beside the bundle" $?

run -- --yes --load
grep -qx 'env PERCOLATOR_UI=local ALLOW=1 PERF=1 LOAD=1' "$work/log"; check "perf: --load turns the load on" $?
grep -q "^summary $work/runs/.*-load.xcresult$" "$work/log"; check "perf: names the run load" $?

run STUB_STATUS=65 -- --yes
[[ $status -eq 65 ]] && grep -q '^summary ' "$work/log"
check "perf: a failed run still summarizes, and exits with the run's status" $?

run -- --yes --fast
[[ $status -eq 2 ]] && [[ ! -s "$work/log" ]]; check "perf: an unknown argument runs nothing" $?

if [[ $failures -gt 0 ]]; then
  echo "$failures failed"
  exit 1
fi
echo "all passed"
