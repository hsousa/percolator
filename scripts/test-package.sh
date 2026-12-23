#!/usr/bin/env bash
# One package lane of scripts/test.sh: `swift test`, then (with --ios) an iOS build of the package's scheme (ADR 0002:
# Protocol, Client and UI must build for iOS). Exit 0 only when both pass. Each is a plain command the xcslot shims queue
# as its own run (#1011); a `swift test` that exits 0 without a summary is the shim's to fail (#825).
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
# a test starts (and its clock runs) only once one of 64 places is free. PercolatorCore boots a daemon (SQLite, watchers,
# git and child processes) per test, and at 64 a full run stalled whole-process and timed out 1-6 daemon tests in about
# 3 of 7 runs at ordinary load (#1331): 16 places passed 4 of 4 runs at load 24-60 (32: 3 of 4). PercolatorUI's hosted
# tests share the main actor, so each wait queues behind the other places' turns: at 64 a wait resumed 0.3-2 s late and
# transcript tests hit their limit; 8 passed at load 33-162, a run no longer than at 16 (#1543). The caller's value wins.
width=64
case "$(basename "$dir")" in
  PercolatorCore) width=16 ;;
  PercolatorUI) width=8 ;;
esac
export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:-$width}
if [[ $build_only -eq 1 ]]; then
  swift build --package-path "$dir" --build-tests "$@" || status=$?
else
  # Both streams merged, as callers read them.
  swift test --package-path "$dir" "$@" 2>&1 || status=$?
fi
# 75 (queue full) and 124 (hung, killed) end the lane as they are.
if [[ $ios -eq 1 && $status -ne 75 && $status -ne 124 ]]; then
  scheme=$(basename -- "$dir")
  echo "== $scheme (iOS build)"
  # The iOS build's DerivedData lives in the lane's scratch path (the caller's --scratch-path, else <pkg>/.build), never
  # Xcode's shared one: two lanes of one package (test.sh and diff-coverage.sh) would build in it at once (#815).
  scratch="$dir/.build" previous=""
  for argument in "$@"; do
    [[ "$previous" == --scratch-path ]] && scratch=$argument
    [[ "$argument" == --scratch-path=* ]] && scratch=${argument#--scratch-path=}
    previous=$argument
  done
  [[ "$scratch" == /* ]] || scratch="$PWD/$scratch"
  rc=0
  (cd "$dir" && xcodebuild build -quiet -scheme "$scheme" -destination generic/platform=iOS -skipPackagePluginValidation \
    -derivedDataPath "$scratch/ios-derived-data") || rc=$?
  if [[ $rc -ne 0 ]]; then
    echo "test-package.sh: $scheme does not build for iOS (xcodebuild exit $rc)" >&2
    [[ $status -eq 0 ]] && status=$rc
  fi
fi
exit $status
