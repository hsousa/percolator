#!/usr/bin/env bash
# The perf numbers of #626 in one command: sidebar row-switch latency (RowSwitchPerfUITests, `session.switch` signpost;
# one-turn and LargeTranscript conversations, #743) and transcript scroll hitches (TranscriptScrollPerfUITests,
# XCTHitchMetric), on this Mac's screen, in an optimized build. Read docs/internals/perf.md first.
#   scripts/perf.sh            idle
#   scripts/perf.sh --load     under PerfLoad: one busy `yes` per core + a real build running in another session
#   --yes                      skip the confirmation (the run takes over the screen ~15 min; Percolator Dev must be quit)
# Prints the summary (scripts/perf-summary.sh) and keeps it with the result bundle in .build/perf/<stamp>-<idle|load>.
# The build is the Debug configuration (its test knobs, identity and home) compiled like Release (-O, whole module; the
# embedded daemon -O but not whole-module: PERCOLATOR_PERF_BUILD), in its own DerivedData so Debug builds stay warm.
# Never run by an agent: the person starts it (apps/mac/UITests/AGENTS.md run policy).
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# Env-overridable for scripts/tests/test-perf.sh (runs dir too: PERCOLATOR_PERF_RUNS).
test_sh=${PERCOLATOR_PERF_TEST:-$root/scripts/test.sh}
summary_sh=${PERCOLATOR_PERF_SUMMARY:-$root/scripts/perf-summary.sh}

usage() { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//' >&2; }

load=0
confirmed=0
for argument in "$@"; do
  case "$argument" in
    --load) load=1 ;;
    --yes) confirmed=1 ;;
    -h | --help) usage; exit 0 ;;
    *) echo "perf.sh: unknown argument '$argument'" >&2; usage; exit 2 ;;
  esac
done

if [[ $confirmed -eq 0 ]]; then
  if [[ ! -t 0 ]]; then
    echo "perf.sh: the run takes over this Mac's screen; start it from a terminal, or pass --yes" >&2
    exit 2
  fi
  read -r -p "perf.sh takes over this Mac's screen for ~15 min (quit Percolator Dev first). Start? [y/N] " answer
  [[ "$answer" == [yY]* ]] || exit 1
fi

scenario=idle
[[ $load -eq 1 ]] && scenario=load
runs=${PERCOLATOR_PERF_RUNS:-$root/.build/perf}
mkdir -p "$runs"
out="$runs/$(date +%Y%m%d-%H%M%S)-$scenario"

export TEST_RUNNER_PERCOLATOR_PERF=1
if [[ $load -eq 1 ]]; then export TEST_RUNNER_PERCOLATOR_PERF_LOAD=1; else unset TEST_RUNNER_PERCOLATOR_PERF_LOAD; fi
rc=0
PERCOLATOR_UI=local PERCOLATOR_ALLOW_LOCAL=1 "$test_sh" --ui \
  -only-testing:PercolatorMacUITests/RowSwitchPerfUITests/testRowSwitchLatencyMeasurement \
  -only-testing:PercolatorMacUITests/RowSwitchPerfUITests/testLargeTranscriptRowSwitchLatencyMeasurement \
  -only-testing:PercolatorMacUITests/TranscriptScrollPerfUITests/testScrollingOverTableHeavyAnswersHitchMeasurement \
  -derivedDataPath "$runs/DerivedData" \
  -resultBundlePath "$out.xcresult" \
  SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=wholemodule GCC_OPTIMIZATION_LEVEL=s PERCOLATOR_PERF_BUILD=YES \
  || rc=$?

echo "== perf ($scenario): $out.xcresult"
summary_rc=0
"$summary_sh" "$out.xcresult" > "$out.txt" || summary_rc=$?
cat "$out.txt"
[[ $rc -ne 0 ]] && exit $rc
exit $summary_rc
