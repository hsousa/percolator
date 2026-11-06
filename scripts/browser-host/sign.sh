#!/usr/bin/env bash
# Signs Percolator Browser Host.app inside out with the hardened runtime and per-helper entitlements
# (helpers/browser-host/entitlements), then verifies every nested item with `codesign --verify --strict`.
# Never --deep (it would overwrite the per-helper entitlements).
#   sign.sh [app]   default helpers/browser-host/out/Percolator Browser Host.app
# Modes (env SIGN_MODE):
#   (unset|adhoc)   identity "-", --timestamp=none; disable-library-validation added to everything that loads CEF
#                   (an ad hoc signature has no Team ID, so library validation would refuse the framework)
#   install         identity $EXPANDED_CODE_SIGN_IDENTITY (Xcode build setting; required), --timestamp; library
#                   validation stays on except for the plugin helper (same Team ID everywhere)
#   identity        as install but --timestamp=none (a plain Release build: works offline; never notarized);
#                   an empty or "-" identity (Release "Sign to Run Locally") = adhoc
# Order: framework dylibs -> framework -> Renderer/GPU/Plugin/plain helper (own entitlements) -> host app.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
ent="$root/helpers/browser-host/entitlements"
name="Percolator Browser Host"
app="${1:-$root/helpers/browser-host/out/$name.app}"
mode="${SIGN_MODE:-adhoc}"
# identity with no real identity (empty, or "-" = Xcode's "Sign to Run Locally") is an ad hoc signature.
if [ "$mode" = identity ] && { [ -z "${EXPANDED_CODE_SIGN_IDENTITY:-}" ] || [ "$EXPANDED_CODE_SIGN_IDENTITY" = - ]; }; then
  mode=adhoc
fi

case "$mode" in
  adhoc) identity="-"; stamp=(--timestamp=none) ;;
  install|identity)
    identity="${EXPANDED_CODE_SIGN_IDENTITY:-}"
    [ -n "$identity" ] && [ "$identity" != - ] ||
      { echo "error: SIGN_MODE=$mode needs a real EXPANDED_CODE_SIGN_IDENTITY (got '${identity}')" >&2; exit 1; }
    if [ "$mode" = install ]; then stamp=(--timestamp); else stamp=(--timestamp=none); fi ;;
  *) echo "error: SIGN_MODE must be adhoc, identity or install (got $mode)" >&2; exit 2 ;;
esac
[ -d "$app" ] || { echo "error: no app at $app" >&2; exit 1; }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/browser-host-sign.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

# Entitlements file for a binary: adhoc adds disable-library-validation (everything here loads CEF).
ents() { # plist-name -> path
  local p="$tmp/$1" res
  cp "$ent/$1" "$p"
  if [ "$mode" = adhoc ]; then
    if ! res="$(/usr/libexec/PlistBuddy -c "Add :com.apple.security.cs.disable-library-validation bool true" "$p" 2>&1)"; then
      case "$res" in
        *"Entry Already Exists"*) ;;
        *) echo "error: PlistBuddy failed on $1: $res" >&2; exit 1 ;;
      esac
    fi
  fi
  echo "$p"
}

signed=()
sign() { # target [entitlements-plist-name]
  local args=(--force --options runtime "${stamp[@]}" --sign "$identity")
  if [ -n "${2:-}" ]; then args+=(--entitlements "$(ents "$2")"); fi
  local res
  if ! res="$(codesign "${args[@]}" "$1" 2>&1)"; then
    echo "error: codesign failed on $1: $res" >&2
    exit 1
  fi
  signed+=("$1")
}

fw="$app/Contents/Frameworks/Chromium Embedded Framework.framework"
while IFS= read -r -d '' f; do sign "$f"; done < <(find "$fw" -type f \( -name '*.dylib' -o -name '*.so' \) -print0 | LC_ALL=C sort -z)
sign "$fw"
fwdir="$app/Contents/Frameworks"
sign "$fwdir/$name Helper (Renderer).app" renderer.plist
sign "$fwdir/$name Helper (GPU).app" gpu.plist
sign "$fwdir/$name Helper (Plugin).app" plugin.plist
sign "$fwdir/$name Helper.app" empty.plist
sign "$app" empty.plist

for f in "${signed[@]}"; do
  codesign --verify --strict "$f" || { echo "error: verification failed: $f" >&2; exit 1; }
done
echo "signed ($mode) and verified ${#signed[@]} items: $app"
