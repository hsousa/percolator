#!/usr/bin/env bash
# Run `swift test` for every Percolator package (or one).
#
# Usage:
#   scripts/test.sh                              all packages
#   scripts/test.sh PercolatorCore                   one package
#   scripts/test.sh PercolatorCore --filter Config   extra args go to `swift test`
#
# Pipe through xcsift like the rest of the tooling:
#   scripts/test.sh 2>&1 | xcsift -f toon -E
set -euo pipefail
# swiftc colors diagnostics even when piped; xcsift can't parse colored warnings and reports 0.
export NO_COLOR=1
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)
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
