#!/usr/bin/env bash
# Print the UDID of this worktree's iOS simulator, creating it on first use. stdout = the UDID only; notes on stderr.
#
# Usage: scripts/ios-simulator.sh
#
# Name: `ptr-<slug>-iPhone`, slug = the checkout's directory name minus one leading `ptr-` (`ptr-4` -> `ptr-4-iPhone`,
# `foo` -> `ptr-foo-iPhone`); the main checkout (`percolator`) -> `ptr-main-iPhone`. One per worktree, so parallel
# worktrees never share a device.
# Created with `simctl create` (never `clone`: a clone keeps the source's runtime) on the newest available iOS runtime
# that supports the device type. A same-named simulator on a removed runtime (isAvailable false) counts as missing.
# Ownership and cleanup: xcslot's simulator registry. The simulator is registered to this worktree (`xcslot sim
# register`), so archiving its Percolator session deletes it, and `xcslot sim prune` (run after each creation) deletes
# those whose worktree is gone. A same-named simulator registered to another worktree that still exists is refused
# (two checkouts mapping to one name, e.g. `ptr-x` and `x`).
# Creation runs under lockf: two runs in one worktree never create two simulators.
#
# PERCOLATOR_IOS_SIMULATOR=<udid>   use that simulator: no lookup, create or register
# PERCOLATOR_IOS_DEVICE_TYPE        device type name (default "iPhone 17")
# PERCOLATOR_XCRUN, PERCOLATOR_XCSLOT, PERCOLATOR_LOCKF   test hooks (default xcrun, scripts/xcslot, /usr/bin/lockf)
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd -P)

if [[ -n "${PERCOLATOR_IOS_SIMULATOR:-}" ]]; then
  echo "$PERCOLATOR_IOS_SIMULATOR"
  exit 0
fi

xcrun=${PERCOLATOR_XCRUN:-xcrun}
xcslot=${PERCOLATOR_XCSLOT:-$root/scripts/xcslot}
device_type=${PERCOLATOR_IOS_DEVICE_TYPE:-iPhone 17}
base=$(basename -- "$root")
case "$base" in
  percolator) slug=main ;;
  ptr-?*) slug=${base#ptr-} ;;
  *) slug=$base ;;
esac
name="ptr-$slug-iPhone"

if [[ -z "${PERCOLATOR_IOS_SIM_LOCKED:-}" ]]; then
  tmp=${TMPDIR:-/tmp}
  lock="${tmp%/}/percolator-ios-simulator-$name.lock"
  PERCOLATOR_IOS_SIM_LOCKED=1 exec "${PERCOLATOR_LOCKF:-/usr/bin/lockf}" -k -t 300 "$lock" "${BASH_SOURCE[0]}" "$@"
fi

# Newest runtime's device first when the name exists on several: keys end in the version (`…iOS-27-10`), compared as
# numbers (27.10 > 27.2).
udid=$("$xcrun" simctl list devices -j | jq -r --arg n "$name" '
  [.devices | to_entries
   | sort_by(.key | [scan("[0-9]+")] | map(tonumber)) | reverse | .[] | .value[]
   | select(.name == $n and .isAvailable != false) | .udid]
  | first // empty')

register() {
  "$xcslot" sim register "$1" --worktree "$root" >&2 \
    || echo "ios-simulator.sh: could not register $name ($1) with xcslot; delete it by hand once this worktree is gone" >&2
}

if [[ -n "$udid" ]]; then
  registered=$("$xcslot" sim list --json 2> /dev/null) || registered='[]'
  owner=$(jq -r --arg u "$udid" '[.[]? | select(.udid == $u) | .worktree] | first // empty' <<< "$registered" 2> /dev/null) || owner=""
  if [[ -n "$owner" && "$owner" != "$root" && -d "$owner" ]]; then
    echo "ios-simulator.sh: simulator $name ($udid) belongs to $owner; rename one of the two checkouts" >&2
    exit 1
  fi
  [[ "$owner" == "$root" ]] || register "$udid"
  echo "$udid"
  exit 0
fi

type_id=$("$xcrun" simctl list devicetypes -j | jq -r --arg n "$device_type" '[.devicetypes[] | select(.name == $n) | .identifier] | first // empty')
if [[ -z "$type_id" ]]; then
  echo "ios-simulator.sh: no simulator device type named '$device_type' (PERCOLATOR_IOS_DEVICE_TYPE)" >&2
  exit 1
fi
runtime=$("$xcrun" simctl list runtimes available -j | jq -r --arg d "$type_id" '
  [.runtimes[] | select(.platform == "iOS" and .isAvailable == true)
   | select([.supportedDeviceTypes[]?.identifier] | index($d) != null)]
  | sort_by(.version | split(".") | map(tonumber)) | last | select(. != null) | .identifier')
if [[ -z "$runtime" ]]; then
  echo "ios-simulator.sh: no available iOS runtime supports '$device_type'; install one (Xcode > Settings > Components)" >&2
  exit 1
fi
echo "ios-simulator.sh: creating $name ($device_type, $runtime)" >&2
udid=$("$xcrun" simctl create "$name" "$type_id" "$runtime")
register "$udid"
"$xcslot" sim prune >&2 || true
echo "$udid"
