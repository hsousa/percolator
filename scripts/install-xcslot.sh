#!/usr/bin/env bash
# Build xcslot (release) and install it as ~/.local/bin/xcslot (override: XCSLOT_INSTALL_DIR), so `xcslot` is on PATH
# for any project. scripts/xcslot prefers an installed copy over the repo build; rerun this after xcslot changes.
# --shims also runs `xcslot shims install`: xcodebuild/swift/xcrun shims in the user shims dir (XCSLOT_SHIMS_DIR, default
# ~/.local/share/xcslot/shims) that queue builds; put that dir first on PATH.
set -euo pipefail
shims=0
for argument in "$@"; do
  case "$argument" in
    --shims) shims=1 ;;
    *) echo "usage: install-xcslot.sh [--shims]" >&2; exit 64 ;;
  esac
done
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)
dest=${XCSLOT_INSTALL_DIR:-$HOME/.local/bin}
package="$root/packages/PercolatorSlots"
swift build -c release --package-path "$package" --scratch-path "$package/.build/shim" --product xcslot
mkdir -p "$dest"
install -m 755 "$package/.build/shim/release/xcslot" "$dest/xcslot"
echo "installed $dest/xcslot"
if ((shims)); then "$dest/xcslot" shims install; fi
case ":$PATH:" in *":$dest:"*) ;; *) echo "note: $dest is not on PATH" >&2 ;; esac
