#!/usr/bin/env bash
# One package lane of scripts/test.sh, run inside that package's xcslot ticket: `swift test`, then (with --ios) an iOS
# build of the package's scheme (ADR 0002: Protocol, Client and UI must build for iOS). Exit 0 only when both pass.
# --build-only (#753, `test.sh <pkg> --build`): `swift build --build-tests` instead of `swift test`.
#
# Usage: scripts/test-package.sh [--ios] [--build-only] <package dir> [swift test args...]
set -uo pipefail
ios=0
if [[ "${1:-}" == --ios ]]; then
  ios=1
  shift
fi
build_only=0
if [[ "${1:-}" == --build-only ]]; then
  build_only=1
  shift
fi
dir=${1:?usage: test-package.sh [--ios] [--build-only] <package dir> [swift test args...]}
shift
status=0
# Swift Testing starts every test at once and a test's time limit counts the time it waits for a cooperative thread:
# whole Core runs (6000+ tests) failed ~1500 on their 60 s limit while CPU-bound fixtures held the pool (#588). Capped,
# a test starts (and its clock runs) only once one of 64 places is free. The caller's value wins.
export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:-64}
# The ticket's share of the machine (#682): xcslot adds it to a bare `swift`/`xcodebuild` command itself, but this script
# is the ticket's command, so it passes it on. Before the caller's args: a caller's own -j comes later and wins.
jobs=() xcode_jobs=()
if [[ "${XCSLOT_JOBS:-}" =~ ^[1-9][0-9]*$ ]]; then
  jobs=(-j "$XCSLOT_JOBS")
  xcode_jobs=(-jobs "$XCSLOT_JOBS")
fi
if [[ $build_only -eq 1 ]]; then
  swift build --package-path "$dir" --build-tests ${jobs[@]+"${jobs[@]}"} "$@" || status=$?
else
  # A test process that ends mid-run without a crash (#825: its main run loop stopped, the async `main` exited 0) leaves
  # `swift test` at 0 with tests never run; only Swift Testing's closing `Test run with N tests …` line shows the run
  # finished. Output still streams (both streams, merged, as callers read them); a copy is searched for that line.
  output=$(mktemp)
  trap 'rm -f "$output"' EXIT
  swift test --package-path "$dir" ${jobs[@]+"${jobs[@]}"} "$@" 2>&1 | tee "$output"
  status=${PIPESTATUS[0]}
  if [[ $status -eq 0 ]] && ! grep -Eq 'Test run with [0-9]+ tests?( in [0-9]+ suites?)? (passed|failed)' "$output"; then
    echo "test-package.sh: $(basename -- "$dir"): swift test exited 0 without a Swift Testing summary: the test process ended mid-run" >&2
    status=1
  fi
fi
if [[ $ios -eq 1 ]]; then
  scheme=$(basename -- "$dir")
  echo "== $scheme (iOS build)"
  # The iOS build's DerivedData lives in the lane's scratch path (the caller's --scratch-path, else <pkg>/.build): the one
  # folder the ticket claims (XCSLOT_BUILD_DIR), so two lanes of one package (test.sh and diff-coverage.sh) never build
  # in one shared DerivedData at once (#815: "database is locked").
  scratch="$dir/.build" previous=""
  for argument in "$@"; do
    [[ "$previous" == --scratch-path ]] && scratch=$argument
    [[ "$argument" == --scratch-path=* ]] && scratch=${argument#--scratch-path=}
    previous=$argument
  done
  [[ "$scratch" == /* ]] || scratch="$PWD/$scratch"
  rc=0
  (cd "$dir" && xcodebuild build -quiet -scheme "$scheme" -destination generic/platform=iOS -skipPackagePluginValidation \
    -derivedDataPath "$scratch/ios-derived-data" ${xcode_jobs[@]+"${xcode_jobs[@]}"}) || rc=$?
  if [[ $rc -ne 0 ]]; then
    echo "test-package.sh: $scheme does not build for iOS (xcodebuild exit $rc)" >&2
    [[ $status -eq 0 ]] && status=$rc
  fi
fi
exit $status
