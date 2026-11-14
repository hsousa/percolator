#!/usr/bin/env bash
# Prints the performance metrics of a perf run's result bundle (#626): one line per test and metric, with the median,
# the range and the iteration count. scripts/perf.sh runs it; also usable on any .xcresult holding measure() metrics.
#   scripts/perf-summary.sh <run.xcresult>
#   scripts/perf-summary.sh --json <metrics.json>    (the output of `xcresulttool get test-results metrics`)
# Exit 1 when the bundle holds no metrics (the measured tests were skipped or failed before measuring).
set -euo pipefail

usage() { sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//' >&2; }

if [[ $# -eq 2 && "$1" == --json ]]; then
  json=$(cat -- "$2")
elif [[ $# -eq 1 && "$1" != -* ]]; then
  json=$(xcrun xcresulttool get test-results metrics --path "$1" --compact)
else
  usage
  exit 2
fi

summary=$(jq -r '
  def fmt: if . == null then "-" elif (. | fabs) >= 100 then (. | round | tostring)
    else ((. * 100 | round) / 100 | tostring) end;
  .[]? | (.testIdentifier | split("/") | .[-2:] | join("/") | sub("\\(\\)$"; "")) as $test
  | .testRuns[]? | .metrics[]? | select((.measurements | length) > 0)
  | (.measurements | sort) as $m
  | "\($test)  \(.displayName): median \($m[($m | length / 2 | floor)] | fmt) \(.unitOfMeasurement)"
    + " (min \($m[0] | fmt), max \($m[-1] | fmt), n \($m | length))"
' <<< "$json")

if [[ -z "$summary" ]]; then
  echo "perf-summary: no metrics in the result (were the measured tests skipped? PERCOLATOR_PERF unset?)" >&2
  exit 1
fi
printf '%s\n' "$summary"
