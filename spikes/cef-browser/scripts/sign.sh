#!/usr/bin/env bash
# Signs out/PercolatorCEFHost.app (and out/CEFViewer.app) inside out with the
# hardened runtime and per-helper entitlements. No --deep: it would overwrite
# the per-helper entitlements.
#   sign.sh adhoc   identity "-"; library validation is turned off on every
#                   binary that loads CEF (an ad hoc signature has no Team ID,
#                   so hardened library validation would refuse the framework);
#                   CEFViewer does not load CEF and keeps it on
#   sign.sh devid   Developer ID Application identity, --timestamp, library
#                   validation stays on (same Team ID everywhere); fails before
#                   touching anything if the identity is not in the keychain
# Env: PCEF_SIGN_IDENTITY overrides the devid identity name.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
out="$here/out"
ent="$here/entitlements"
mode="${1:-}"
case "$mode" in
  adhoc) identity="-"; stamp=(--timestamp=none) ;;
  devid) identity="${PCEF_SIGN_IDENTITY:-Developer ID Application: Hugo Sousa (THP5S299RN)}"; stamp=(--timestamp) ;;
  *) awk 'NR==1{next} /^#/{sub(/^# ?/,""); print; next} {exit}' "$0"; exit 2 ;;
esac

if [ "$mode" = devid ]; then
  if ! security find-identity -v -p codesigning | grep -qF "$identity"; then
    echo "error: signing identity not found in keychain: $identity" >&2
    echo "nothing was signed; set PCEF_SIGN_IDENTITY to an installed identity" >&2
    exit 1
  fi
fi

host="$out/PercolatorCEFHost.app"
fw="$host/Contents/Frameworks/Chromium Embedded Framework.framework"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# entitlements file for a binary; adhoc adds disable-library-validation
# unless the binary does not load CEF (arg 2 = nocef)
ents() { # plist-name [nocef] -> path
  local p="$tmp/$1" res
  cp "$ent/$1" "$p"
  if [ "$mode" = adhoc ] && [ "${2:-}" != nocef ]; then
    if ! res="$(/usr/libexec/PlistBuddy -c "Add :com.apple.security.cs.disable-library-validation bool true" "$p" 2>&1)"; then
      case "$res" in
        *"Entry Already Exists"*) ;;
        *) echo "error: PlistBuddy failed on $1: $res" >&2; exit 1 ;;
      esac
    fi
  fi
  echo "$p"
}

sign() { # target [entitlements-plist-name [nocef]]
  local args=(--force --options runtime "${stamp[@]}" --sign "$identity")
  if [ -n "${2:-}" ]; then args+=(--entitlements "$(ents "$2" "${3:-}")"); fi
  codesign "${args[@]}" "$1"
}

if [ -d "$host" ]; then
  # 1. every dylib/so inside the framework, then the framework
  while IFS= read -r -d '' f; do sign "$f"; done < <(find "$fw" -type f \( -name '*.dylib' -o -name '*.so' \) -print0)
  sign "$fw"
  # 2. helpers, each with its own entitlements
  fwdir="$host/Contents/Frameworks"
  sign "$fwdir/PercolatorCEFHost Helper (Renderer).app" renderer.plist
  sign "$fwdir/PercolatorCEFHost Helper (GPU).app" gpu.plist
  sign "$fwdir/PercolatorCEFHost Helper (Plugin).app" plugin.plist
  sign "$fwdir/PercolatorCEFHost Helper.app" empty.plist
  # 3. the host app
  sign "$host" empty.plist
  echo "signed ($mode): $host"
fi

if [ -d "$out/CEFViewer.app" ]; then
  sign "$out/CEFViewer.app" empty.plist nocef
  echo "signed ($mode): $out/CEFViewer.app"
fi
