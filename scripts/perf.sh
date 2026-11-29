#!/usr/bin/env bash
# The perf numbers of #626 in one command: sidebar row-switch latency (RowSwitchPerfUITests, `session.switch` signpost;
# one-turn and LargeTranscript conversations, #743) and transcript scroll hitches (TranscriptScrollPerfUITests,
# XCTHitchMetric: over table-heavy answers, and into a Load earlier page as it lands, #768), on this Mac's screen, in an
# optimized build. Read docs/internals/perf.md first.
#   scripts/perf.sh            idle
#   scripts/perf.sh --load     under PerfLoad: one busy `yes` per core + a real build running in another session
#   scripts/perf.sh --trace    only the LargeTranscript row switch, the app recorded by xctrace (Time Profiler + signposts)
#   --yes                      skip the confirmation (the run takes over the screen ~20 min; Percolator Dev must be quit)
# Prints the summary (scripts/perf-summary.sh) and keeps it with the result bundle in .build/perf/<stamp>-<idle|load>
# (--trace: also <stamp>-<idle|load>.trace, xctrace's own output in .trace.log). Only the newest PERCOLATOR_PERF_KEEP
# (default 5) runs keep their bundle and trace; every .txt summary stays (#798, scripts/retention.sh).
# The build is the Debug configuration (its test knobs, identity and home) compiled like Release (-O, whole module; the
# embedded daemon -O but not whole-module: PERCOLATOR_PERF_BUILD), in its own DerivedData so Debug builds stay warm.
# Never run by an agent: the person starts it (apps/mac/UITests/AGENTS.md run policy).
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# Env-overridable for scripts/tests/test-perf.sh (runs dir too: PERCOLATOR_PERF_RUNS).
test_sh=${PERCOLATOR_PERF_TEST:-$root/scripts/test.sh}
summary_sh=${PERCOLATOR_PERF_SUMMARY:-$root/scripts/perf-summary.sh}
xctrace=(xcrun xctrace)
[[ -n "${PERCOLATOR_PERF_XCTRACE:-}" ]] && xctrace=("$PERCOLATOR_PERF_XCTRACE")
# The app's process name (the Debug product), as pgrep -x sees it.
app_name=${PERCOLATOR_PERF_APP:-Percolator Dev}
# Seconds xctrace gets to save the trace after the run before it is interrupted.
trace_grace=${PERCOLATOR_PERF_TRACE_GRACE:-300}

usage() { sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//' >&2; }
# retention_keep, stale_perf_runs, prune_stale.
source "$root/scripts/retention.sh"

load=0
confirmed=0
trace=0
for argument in "$@"; do
  case "$argument" in
    --load) load=1 ;;
    --yes) confirmed=1 ;;
    --trace) trace=1 ;;
    -h | --help) usage; exit 0 ;;
    *) echo "perf.sh: unknown argument '$argument'" >&2; usage; exit 2 ;;
  esac
done

keep=$(retention_keep PERCOLATOR_PERF_KEEP "$RETENTION_PERF_DEFAULT") || exit 2

if [[ $confirmed -eq 0 ]]; then
  if [[ ! -t 0 ]]; then
    echo "perf.sh: the run takes over this Mac's screen; start it from a terminal, or pass --yes" >&2
    exit 2
  fi
  read -r -p "perf.sh takes over this Mac's screen for ~20 min (quit Percolator Dev first). Start? [y/N] " answer
  [[ "$answer" == [yY]* ]] || exit 1
fi

scenario=idle
[[ $load -eq 1 ]] && scenario=load
runs=${PERCOLATOR_PERF_RUNS:-$root/.build/perf}
mkdir -p "$runs"
out="$runs/$(date +%Y%m%d-%H%M%S)-$scenario"

export TEST_RUNNER_PERCOLATOR_PERF=1
if [[ $load -eq 1 ]]; then export TEST_RUNNER_PERCOLATOR_PERF_LOAD=1; else unset TEST_RUNNER_PERCOLATOR_PERF_LOAD; fi

tests=(
  -only-testing:PercolatorMacUITests/RowSwitchPerfUITests/testRowSwitchLatencyMeasurement
  -only-testing:PercolatorMacUITests/RowSwitchPerfUITests/testLargeTranscriptRowSwitchLatencyMeasurement
  -only-testing:PercolatorMacUITests/TranscriptScrollPerfUITests/testScrollingOverTableHeavyAnswersHitchMeasurement
  -only-testing:PercolatorMacUITests/TranscriptScrollPerfUITests/testScrollingIntoAnEarlierPageHitchMeasurement
)
[[ $trace -eq 1 ]] && tests=(-only-testing:PercolatorMacUITests/RowSwitchPerfUITests/testLargeTranscriptRowSwitchLatencyMeasurement)

# --trace: waits for the app the test launches (one not running now) and records it until it exits (the test's teardown
# terminates it). perl restores SIGINT, which a background job ignores, so a recording left running can be interrupted.
tracer=
if [[ $trace -eq 1 ]]; then
  running=" $(pgrep -x "$app_name" | tr '\n' ' ' || true)"  # pgrep exits 1 with no match
  (
    while :; do
      for pid in $(pgrep -x "$app_name"); do
        [[ "$running" == *" $pid "* ]] && continue
        echo "attaching $pid"
        exec perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV or die "perf.sh: $ARGV[0]: $!\n"' -- "${xctrace[@]}" record \
          --template 'Time Profiler' --instrument os_signpost --attach "$pid" --output "$out.trace" --no-prompt
      done
      sleep 0.2
    done
  ) > "$out.trace.log" 2>&1 &
  tracer=$!
fi

# True once the tracer is gone, within $1 seconds.
tracer_exits_within() {
  local polls=$(($1 * 5))
  while kill -0 "$tracer" 2> /dev/null; do
    [[ $polls -le 0 ]] && return 1
    polls=$((polls - 1))
    sleep 0.2
  done
}

rc=0
# This screen, never the VM (#1011: the shim would route there): measured here, by the person.
XCSLOT_VM=0 XCSLOT_UI_SCREEN=1 "$test_sh" --ui \
  "${tests[@]}" \
  -derivedDataPath "$runs/DerivedData" \
  -resultBundlePath "$out.xcresult" \
  SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=wholemodule GCC_OPTIMIZATION_LEVEL=s PERCOLATOR_PERF_BUILD=YES \
  || rc=$?

trace_rc=0
if [[ -n "$tracer" ]]; then
  if ! grep -q '^attaching ' "$out.trace.log"; then
    kill "$tracer" 2> /dev/null || true
    echo "perf.sh: no trace: '$app_name' never started" >&2
    trace_rc=1
  elif ! tracer_exits_within "$trace_grace"; then
    kill -INT "$tracer" 2> /dev/null || true
    tracer_exits_within 60 || kill "$tracer" 2> /dev/null || true
  fi
  wait "$tracer" 2> /dev/null || true
  if [[ $trace_rc -eq 0 && ! -e "$out.trace" ]]; then
    echo "perf.sh: no trace: xctrace saved none (see $out.trace.log)" >&2
    trace_rc=1
  fi
  [[ $trace_rc -eq 0 ]] && echo "== trace: $out.trace"
fi

echo "== perf ($scenario): $out.xcresult"
summary_rc=0
"$summary_sh" "$out.xcresult" > "$out.txt" || summary_rc=$?
cat "$out.txt"
stale_perf_runs "$runs" "$keep" | prune_stale
[[ $rc -ne 0 ]] && exit $rc
[[ $summary_rc -ne 0 ]] && exit $summary_rc
exit $trace_rc
