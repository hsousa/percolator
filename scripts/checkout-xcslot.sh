#!/usr/bin/env bash
# Build this checkout's xcslot (release) and print its path: for working on xcslot itself (#1011). The queue itself
# runs Percolator's bundled copy (the shims); this one is for the scripts that exercise the checkout's code (the
# benchmark, live checks) and for manual runs: `"$(scripts/checkout-xcslot.sh)" status`.
#
# Usage: scripts/checkout-xcslot.sh      stdout = the binary's path only; build output on stderr
set -euo pipefail
package=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../packages/PercolatorSlots" &> /dev/null && pwd)
# Its own scratch path keeps SwiftPM's lock off a concurrent `swift test` of the package.
swift build --quiet -c release --package-path "$package" --scratch-path "$package/.build/cli" --product xcslot >&2
echo "$package/.build/cli/release/xcslot"
