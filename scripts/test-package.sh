#!/usr/bin/env bash
# One package lane of scripts/test.sh, run inside that package's xcslot ticket: `swift test`, then (with --ios) an iOS
# build of the package's scheme (ADR 0002: Protocol, Client and UI must build for iOS). Exit 0 only when both pass.
#
# Usage: scripts/test-package.sh [--ios] <package dir> [swift test args...]
set -uo pipefail
ios=0
if [[ "${1:-}" == --ios ]]; then
  ios=1
  shift
fi
dir=${1:?usage: test-package.sh [--ios] <package dir> [swift test args...]}
shift
status=0
swift test --package-path "$dir" "$@" || status=$?
if [[ $ios -eq 1 ]]; then
  scheme=$(basename -- "$dir")
  echo "== $scheme (iOS build)"
  rc=0
  (cd "$dir" && xcodebuild build -quiet -scheme "$scheme" -destination generic/platform=iOS -skipPackagePluginValidation) || rc=$?
  if [[ $rc -ne 0 ]]; then
    echo "test-package.sh: $scheme does not build for iOS (xcodebuild exit $rc)" >&2
    [[ $status -eq 0 ]] && status=$rc
  fi
fi
exit $status
