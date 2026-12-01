#!/usr/bin/env bash
# Build the CEF browser host (#322) with scripts/browser-host/build.sh for this configuration and embed it at
# Contents/Helpers/Percolator Browser Host.app, where percolatord looks for it (Core `Browser/`).
# Signing (scripts/browser-host/sign.sh, inside out with per-helper entitlements, never --deep):
#   Debug                         ad hoc (SIGN_MODE=adhoc), no Team ID, so library validation is off
#   Release (scripts/build.sh)    $EXPANDED_CODE_SIGN_IDENTITY, --timestamp=none (SIGN_MODE=identity): works offline
#   archive (ACTION=install)      $EXPANDED_CODE_SIGN_IDENTITY, --timestamp (SIGN_MODE=install), as notarization needs;
#                                 one that would be ad hoc (no identity, "-", CODE_SIGNING_ALLOWED=NO) fails
# An identity of "-" (Release "Sign to Run Locally") is ad hoc. Build + copy hold out/.lock (lock.sh).
# CEF comes from scripts/browser-host/fetch-cef.sh (cache outside the repo, downloaded once per CEF version). Debug
# without it (offline, first build) warns and leaves the helper out: the daemon reports the browser host unavailable.
# Release and archives fail instead. Unchanged sources skip the build (build.sh's out/.stamp) and the copy (the same
# stamp kept in DERIVED_FILE_DIR).
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

root="$(cd "$SRCROOT/../.." && pwd)"
scripts="$root/scripts/browser-host"
name="Percolator Browser Host"
helpers="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
destination="$helpers/$name.app"
copied="$DERIVED_FILE_DIR/browser-host.stamp"

case "$CONFIGURATION" in
  Debug) build_args=() ;;
  Release) build_args=(--release) ;;
  *) echo "error: unsupported configuration $CONFIGURATION" >&2; exit 1 ;;
esac

# "-" = "Sign to Run Locally": an ad hoc signature, as with no identity at all.
identity="${EXPANDED_CODE_SIGN_IDENTITY:-}"
if [[ "${CODE_SIGNING_ALLOWED:-NO}" == "YES" && -n "$identity" && "$identity" != - && "$CONFIGURATION" == Release ]]; then
  if [[ "${ACTION:-}" == "install" ]]; then export SIGN_MODE=install; else export SIGN_MODE=identity; fi
else
  export SIGN_MODE=adhoc
fi
# An archive is what gets notarized: an ad hoc host (no Team ID, library validation off) must never ship.
if [[ "${ACTION:-}" == "install" && "$SIGN_MODE" == adhoc ]]; then
  echo "error: an archive (ACTION=install) would sign $name.app ad hoc ($CONFIGURATION," \
    "CODE_SIGNING_ALLOWED=${CODE_SIGNING_ALLOWED:-unset}, identity '${identity}'): archive Release with a signing identity" >&2
  exit 1
fi

if ! "$scripts/fetch-cef.sh" > /dev/null; then
  if [[ "$CONFIGURATION" == Debug ]]; then
    echo "warning: CEF isn't available (offline?); $name.app is not embedded and the browser host stays unavailable." \
      "Run scripts/browser-host/fetch-cef.sh once online, then build again." >&2
    rm -rf "$destination" "$copied"
    exit 0
  fi
  echo "error: CEF isn't available: a $CONFIGURATION build needs it (scripts/browser-host/fetch-cef.sh)" >&2
  exit 1
fi

# Held across build.sh (which re-enters it) and the copy: a concurrent build of this checkout (other configuration,
# drive_host.py) would otherwise replace out/ mid-ditto (scripts/browser-host/lock.sh).
# shellcheck source=../../../scripts/browser-host/lock.sh
source "$scripts/lock.sh"
browser_host_lock "$root/helpers/browser-host/out/.lock"
source_app="$("$scripts/build.sh" ${build_args[@]+"${build_args[@]}"})"
stamp="$(cat "$root/helpers/browser-host/out/.stamp")"
# Release (dwarf-with-dsym): the host's and its helpers' dSYMs beside the app's, so an archive keeps them (#720).
if [[ "${DEBUG_INFORMATION_FORMAT:-}" == dwarf-with-dsym && -n "${DWARF_DSYM_FOLDER_PATH:-}" ]]; then
  dsyms="$root/helpers/browser-host/out/dSYMs"
  [[ -d "$dsyms" ]] || { echo "error: no browser host dSYMs in $dsyms (scripts/browser-host/build.sh --release)" >&2; exit 1; }
  mkdir -p "$DWARF_DSYM_FOLDER_PATH"
  for dsym in "$dsyms"/*.dSYM; do
    rm -rf "$DWARF_DSYM_FOLDER_PATH/$(basename "$dsym")"
    ditto "$dsym" "$DWARF_DSYM_FOLDER_PATH/$(basename "$dsym")"
  done
fi
if [[ -d "$destination" && -f "$copied" && "$(cat "$copied")" == "$stamp" ]]; then
  echo "embedded browser host up to date: $destination" >&2
  exit 0
fi

mkdir -p "$helpers" "$DERIVED_FILE_DIR"
rm -rf "$destination" "$copied"
ditto "$source_app" "$destination"
codesign --verify --strict "$destination"
# ditto keeps mtimes; a fresh one on the phase's declared output (`project.xcproj`) makes Xcode re-seal the app.
touch "$destination/Contents/MacOS/$name"
echo "$stamp" > "$copied"
echo "embedded $destination ($SIGN_MODE${identity:+, identity $identity})" >&2
