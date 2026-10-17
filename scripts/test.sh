#!/usr/bin/env bash
# Run `swift test` for every Percolator package (or one).
#
# Usage:
#   scripts/test.sh                              all packages
#   scripts/test.sh PercolatorCore                   one package
#   scripts/test.sh PercolatorCore --filter Config   extra args go to `swift test`
#   scripts/test.sh --mac                        Mac app unit tests (xcodebuild; extra args go to xcodebuild)
#   scripts/test.sh --ui                         Mac app UI tests
#
# Pipe through xcsift like the rest of the tooling:
#   scripts/test.sh 2>&1 | xcsift -f toon -E
set -euo pipefail
# swiftc colors diagnostics even when piped; xcsift can't parse colored warnings and reports 0.
export NO_COLOR=1
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)
if [[ $# -gt 0 && ( "$1" == "--mac" || "$1" == "--ui" ) ]]; then
  mode="$1"; shift
  (cd "$root/apps/mac" && xcodegen generate --spec project.yml --quiet)
  only=PercolatorMacTests
  [[ "$mode" == "--ui" ]] && only=PercolatorMacUITests
  # xcodebuild unions every -only-testing, so the default target only applies when the caller scoped nothing.
  scope=("-only-testing:$only")
  for argument in "$@"; do
    [[ "$argument" == -only-testing:* || "$argument" == -only-testing ]] && scope=()
  done
  exec xcodebuild test \
    -project "$root/apps/mac/Percolator.xcodeproj" \
    -scheme Percolator \
    -destination 'platform=macOS' \
    -skipPackagePluginValidation \
    ${scope[@]+"${scope[@]}"} \
    "$@"
fi
packages=(PercolatorProtocol PercolatorCore PercolatorClient PercolatorUI)
if [[ $# -gt 0 && "$1" != -* ]]; then
  packages=("$1")
  shift
fi
status=0
for package in "${packages[@]}"; do
  dir="$root/packages/$package"
  [[ -d "$dir" ]] || continue
  echo "== $package"
  swift test --package-path "$dir" "$@" || status=1
done
exit $status
