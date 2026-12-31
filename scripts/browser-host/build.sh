#!/usr/bin/env bash
# Builds helpers/browser-host/out/Percolator Browser Host.app (#322): the CEF host + its four helper apps, signed
# (scripts/browser-host/sign.sh; ad hoc unless SIGN_MODE=identity|install). Serialized per checkout by out/.lock
# (lock.sh). Raw clang, no Xcode project; CEF's CMake builds
# only the wrapper library (fetch-cef.sh).
#   build.sh            Debug (-O0 -g)
#   build.sh --release  Release (-O2 -g), dSYMs of the host and its helpers in out/dSYMs (#720, scripts/dsyms)
# Skips everything when nothing that goes into the app changed (stamp: sources, plist template, entitlements, these
# scripts, cef/VERSION, config, build id, signing mode). Prints the app path on stdout, progress on stderr.
# BUILD_ID (CFBundleVersion) = <short sha of the last commit touching helpers/browser-host or helpers/issue-section>-<CEF version>.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
host="$root/helpers/browser-host"
src="$host/src"
sections="$root/helpers/issue-section"
out="$host/out"
name="Percolator Browser Host"
bundle_id=dev.percolator.browser-host
min=27.0

config=debug
case "${1:-}" in
  "") ;;
  --release) config=release ;;
  *) echo "usage: $0 [--release]" >&2; exit 2 ;;
esac

# One build at a time per checkout: everything below reads or replaces out/ (lock.sh; the embed script holds the
# same lock across this script and its copy, so a concurrent build never deletes the app it is copying).
# shellcheck source=lock.sh
source "$here/lock.sh"
browser_host_lock "$out/.lock"

cef="$("$here/fetch-cef.sh")"
cef_ver="$(grep -v '^#' "$here/cef/VERSION" | sed -n 1p)"
sha="$(git -C "$root" log -1 --format=%h -- helpers/browser-host helpers/issue-section 2>/dev/null || true)"
build_id="${sha:-nogit}-$cef_ver"
wrapper="$cef/lib/libcef_dll_wrapper.a"
app="$out/$name.app"
stamp="$out/.stamp"

sources=()
while IFS= read -r -d '' f; do sources+=("$f"); done < <(
  find "$src" -type f \( -name '*.mm' -o -name '*.cc' -o -name '*.m' \) -not -path '*/tests/*' -print0 | LC_ALL=C sort -z)

stamp_input() {
  # The identity only counts when it signs (ad hoc ignores it: an Xcode-run and a shell-run build share the stamp).
  local identity=""
  [ "${SIGN_MODE:-adhoc}" = adhoc ] || identity="${EXPANDED_CODE_SIGN_IDENTITY:-}"
  printf '%s\n' "$config" "$build_id" "${SIGN_MODE:-adhoc}" "$identity" "$cef"
  local f
  while IFS= read -r -d '' f; do
    printf '%s %s\n' "${f#"$root/"}" "$(shasum -a 256 < "$f" | cut -d' ' -f1)"
  done < <(find "$src" "$sections"/*.js "$host/Info.plist.in" "$host/entitlements" "$here/build.sh" "$here/sign.sh" "$here/cef/VERSION" \
             "$wrapper" -type f -print0 | LC_ALL=C sort -z)
}
want="$(stamp_input | shasum -a 256 | cut -d' ' -f1)"
if [ -d "$app" ] && [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$want" ]; then
  echo "up to date: $app" >&2
  echo "$app"
  exit 0
fi
rm -f "$stamp"

case "$config" in
  debug) opt=(-O0 -g) ;;
  release) opt=(-O2 -g) ;;
esac
# NDEBUG in both: the wrapper is a Release build and CEF's headers switch DCHECK code on it.
common=(-arch arm64 -mmacosx-version-min=$min -DNDEBUG "${opt[@]}" -Wall -Wextra -Werror -fexceptions
        -fvisibility-inlines-hidden -isystem "$cef" -I"$src")
cxx=(clang++ "${common[@]}" -std=c++20 -fno-rtti)
obj="$out/obj-$config"
rm -rf "$obj"
mkdir -p "$obj"

host_objs=()
helper_obj=""
for f in "${sources[@]}"; do
  rel="${f#"$src/"}"
  o="$obj/$(printf %s "$rel" | tr '/' '_').o"
  case "$f" in
    *.mm) "${cxx[@]}" -fobjc-arc -fobjc-exceptions -x objective-c++ -c "$f" -o "$o" ;;
    *.m) clang "${common[@]}" -fobjc-arc -x objective-c -c "$f" -o "$o" ;;
    *.cc) "${cxx[@]}" -c "$f" -o "$o" ;;
  esac
  if [ "$rel" = helper.cc ]; then helper_obj="$o"; else host_objs+=("$o"); fi
done
[ -n "$helper_obj" ] || { echo "error: src/helper.cc missing" >&2; exit 1; }

plist() { # name executable bundle-id background-key
  sed -e "s|@NAME@|$1|g" -e "s|@EXECUTABLE@|$2|g" -e "s|@BUNDLE_ID@|$3|g" -e "s|@BACKGROUND_KEY@|$4|g" \
      -e "s|@SHORT_VERSION@|1.0|g" -e "s|@BUILD_ID@|$build_id|g" -e "s|@MIN_SYSTEM@|$min|g" "$host/Info.plist.in"
}

rm -rf "$app" "$out/dSYMs"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks"
frameworks=(-framework AppKit -framework QuartzCore -framework CoreGraphics -framework VideoToolbox -framework CoreMedia
            -framework CoreVideo -framework ImageIO -framework IOSurface -framework Security)
clang++ -arch arm64 -mmacosx-version-min=$min -o "$app/Contents/MacOS/$name" "${host_objs[@]}" "$wrapper" \
  "${frameworks[@]}" -Wl,-ObjC
# Background only: never activated, never frontmost (main.mm).
plist "$name" "$name" "$bundle_id" LSBackgroundOnly > "$app/Contents/Info.plist"
plutil -lint -s "$app/Contents/Info.plist"
mkdir -p "$app/Contents/Resources/issue-section"
cp "$sections"/*.js "$app/Contents/Resources/issue-section/"
# APFS clone: the framework copy costs no disk.
cp -cR "$cef/Release/Chromium Embedded Framework.framework" "$app/Contents/Frameworks/"
# No "(Alerts)" helper: it only posts notifications and triggers a notification permission prompt; CEF runs without.
for suffix in "" " (GPU)" " (Plugin)" " (Renderer)"; do
  hname="$name Helper$suffix"
  h="$app/Contents/Frameworks/$hname.app"
  mkdir -p "$h/Contents/MacOS"
  clang++ -arch arm64 -mmacosx-version-min=$min -o "$h/Contents/MacOS/$hname" "$helper_obj" "$wrapper" -framework AppKit
  kind="$(printf %s "$suffix" | tr -d ' ()' | tr '[:upper:]' '[:lower:]')"
  plist "$hname" "$hname" "$bundle_id.helper${kind:+.$kind}" LSUIElement > "$h/Contents/Info.plist"
done

# Release: the executables' DWARF lives in obj-release/, which the next build replaces; keep it as dSYMs (before
# signing, which doesn't change the UUIDs they match by). embed-browser-host.sh puts them beside the app's.
if [ "$config" = release ]; then
  mkdir -p "$out/dSYMs"
  while IFS= read -r -d '' exe; do
    dsymutil "$exe" -o "$out/dSYMs/$(basename "$exe").dSYM" >&2
  done < <(find "$app/Contents/MacOS" "$app/Contents/Frameworks"/*.app/Contents/MacOS -type f -print0)
fi

"$here/sign.sh" "$app" >&2
echo "$want" > "$stamp"
echo "built ($config, $build_id): $app" >&2
echo "$app"
