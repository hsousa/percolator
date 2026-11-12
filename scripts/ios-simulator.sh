#!/usr/bin/env bash
# Print the UDID of this worktree's iOS simulator, creating it on first use. stdout = the UDID only; notes on stderr.
#
# Usage: scripts/ios-simulator.sh
#
# Name: `ptr-<slug>-iPhone`, slug = the checkout's directory name minus one leading `ptr-` (`ptr-4` -> `ptr-4-iPhone`,
# `foo` -> `ptr-foo-iPhone`); the main checkout (`percolator`) -> `ptr-main-iPhone`. One per worktree, so parallel
# worktrees never share a device.
# Lookup, creation (newest iOS runtime supporting the type, never `clone`), registration to this worktree (archiving
# its Percolator session deletes the simulator), refusal of a name owned by another live checkout and locking:
# `xcslot sim ensure` (packages/PercolatorSlots/AGENTS.md).
#
# PERCOLATOR_IOS_SIMULATOR=<udid>   use that simulator: no lookup, create or register
# PERCOLATOR_IOS_DEVICE_TYPE        device type name (default "iPhone 17")
# PERCOLATOR_XCSLOT                 test hook (default scripts/xcslot)
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd -P)

if [[ -n "${PERCOLATOR_IOS_SIMULATOR:-}" ]]; then
  echo "$PERCOLATOR_IOS_SIMULATOR"
  exit 0
fi

base=$(basename -- "$root")
case "$base" in
  percolator) slug=main ;;
  ptr-?*) slug=${base#ptr-} ;;
  *) slug=$base ;;
esac
rc=0
"${PERCOLATOR_XCSLOT:-$root/scripts/xcslot}" sim ensure --name "ptr-$slug-iPhone" \
  --type "${PERCOLATOR_IOS_DEVICE_TYPE:-iPhone 17}" --worktree "$root" || rc=$?
# 64 = usage: an installed `xcslot` on PATH older than `sim ensure` (the shim prefers it over this checkout's).
((rc != 64)) || echo "ios-simulator.sh: xcslot has no 'sim ensure'; update it (scripts/install-xcslot.sh)" >&2
exit "$rc"
