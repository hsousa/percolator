#!/usr/bin/env bash
# Downloads the pinned CEF minimal distribution (macOS arm64, SHA-1 from scripts/browser-host/cef/VERSION) into a cache
# outside the repo and builds its C++ wrapper library (CMake, arm64 Release, deployment target 27.0). Prints the dir:
#   ${PERCOLATOR_CEF_CACHE:-~/Library/Caches/percolator/cef}/<version>
#     .ok                       distribution extracted and verified
#     lib/libcef_dll_wrapper.a  wrapper (rebuilt if missing)
# --client: the prebuilt cefclient sample instead (A/B comparisons); prints the path of cefclient.app.
# --check [<version>]: compares the pin (or <version>) with the newest stable macOS arm64 build of the CEF builds index
#   (by number; $PERCOLATOR_CEF_INDEX overrides the URL, file:// too). Prints `pinned:`, `latest:`, `chromium:`,
#   `minimal:`/`client:` (latest's SHA-1s); exit 0 up to date, 1 newer out, 2 error. curl + jq only (Linux CI, #1144).
# --bump: rewrites the pin (VERSION lines 1-3, comments kept) to that newest stable build when it is newer (#715); exit 0
#   bumped or up to date, 2 error (VERSION untouched). Then run without arguments to fetch it.
# $PERCOLATOR_CEF_VERSION overrides the VERSION file (tests).
# Safe to run concurrently (each step lands with an atomic rename); progress and logs go to stderr.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
version_file="${PERCOLATOR_CEF_VERSION:-$root/cef/VERSION}"
pinned() { grep -v '^#' "$version_file" | sed -n "$1p"; }
ver="$(pinned 1 || true)"  # empty = no pin line: an error below, never --check's exit 1

# Sets latest, chromium, minimal, client; returns 0 when <current> is up to date, 1 when a newer stable is out, 2 error.
check_latest() {
  local current="$1" index="${PERCOLATOR_CEF_INDEX:-https://cef-builds.spotifycdn.com/index.json}" json result state
  [ -n "$current" ] || { echo "error: no CEF pin in $version_file" >&2; return 2; }
  json="$(curl -fsSL --proto '=https,file' "$index")" || { echo "error: cannot read $index" >&2; return 2; }
  # Version key = the numeric X.Y.Z before the first `+` (jq compares arrays element-wise).
  if ! result="$(jq -er --arg pinned "$current" '
      def key: split("+")[0] | split(".") | map(tonumber);
      def sha($type): first(.files[]? | select(.type == $type) | .sha1) // "";
      [.macosarm64.versions[]? | select(.channel == "stable")] | max_by(.cef_version | key)
      | [.cef_version, .chromium_version, sha("minimal"), sha("client"),
         (if (.cef_version | key) > ($pinned | key) then "newer" else "current" end)]
      | .[]' <<<"$json" 2>/dev/null)"; then
    echo "error: no stable macosarm64 build in $index, or pin '$current' is not X.Y.Z+..." >&2
    return 2
  fi
  { read -r latest; read -r chromium; read -r minimal; read -r client; read -r state; } <<<"$result"
  [ "$state" = current ] && return 0
  return 1
}

if [ "${1:-}" = "--check" ]; then
  current="${2:-$ver}"
  status=0
  check_latest "$current" || status=$?
  [ $status -eq 2 ] && exit 2
  printf 'pinned: %s\nlatest: %s\nchromium: %s\nminimal: %s\nclient: %s\n' \
    "$current" "$latest" "$chromium" "$minimal" "$client"
  exit $status
fi

if [ "${1:-}" = "--bump" ]; then
  status=0
  check_latest "$ver" || status=$?
  case $status in
    0) echo "up to date: $ver"; exit 0 ;;
    2) exit 2 ;;
  esac
  if [ -z "$minimal" ] || [ -z "$client" ]; then
    echo "error: $latest lacks a minimal or client SHA-1 in the index" >&2
    exit 2
  fi
  # Same dir, then rename: never a half-written VERSION.
  new="$(mktemp "$version_file.XXXXXX")"
  awk -v a="$latest" -v b="$minimal" -v c="$client" \
    '/^#/ { print; next } { n++; print (n == 1 ? a : n == 2 ? b : n == 3 ? c : $0) }' "$version_file" >"$new"
  chmod 644 "$new"
  mv -f "$new" "$version_file"
  echo "bumped: $ver -> $latest (Chromium $chromium)"
  exit 0
fi
[ -n "$ver" ] || { echo "error: no CEF pin in $version_file" >&2; exit 1; }
cache="${PERCOLATOR_CEF_CACHE:-$HOME/Library/Caches/percolator/cef}"
min=27.0
tmp=""
trap '[ -n "$tmp" ] && rm -rf "$tmp"' EXIT

fetch() { # dist-suffix sha dest
  local name="cef_binary_${ver}_macosarm64$1" sha="$2" dest="$3"
  [ -f "$dest/.ok" ] && return
  [ -n "$sha" ] || { echo "error: no SHA-1 pinned for $name" >&2; exit 1; }
  mkdir -p "$cache"
  tmp="$(mktemp -d "$cache/dl.XXXXXX")"
  local url
  url="https://cef-builds.spotifycdn.com/$(printf %s "$name" | sed 's/+/%2B/g').tar.bz2"
  echo "fetching $url" >&2
  curl -fSL --proto '=https' --progress-bar -o "$tmp/cef.tar.bz2" "$url" >&2
  if ! echo "$sha  $tmp/cef.tar.bz2" | shasum -a 1 -c - >&2; then
    echo "error: SHA-1 mismatch for $name (expected $sha)" >&2
    exit 1
  fi
  tar -xjf "$tmp/cef.tar.bz2" -C "$tmp"
  rm -f "$tmp/cef.tar.bz2"
  touch "$tmp/$name/.ok"
  # BSD mv into an existing directory nests (dest/<name>) instead of failing: only rename onto an absent dest, and
  # undo a nesting when a concurrent run created dest between the check and the rename (it won; ours is discarded).
  if [ ! -e "$dest" ]; then
    mv "$tmp/$name" "$dest" 2>/dev/null || true
  fi
  [ -e "$dest/$name" ] && rm -rf "$dest/$name"
  [ -f "$dest/.ok" ] || { echo "error: cannot install $dest" >&2; exit 1; }
  rm -rf "$tmp"
  tmp=""
}

if [ "${1:-}" = "--client" ]; then
  dest="$cache/$ver-client"
  fetch _client "$(pinned 3)" "$dest"
  find "$dest" -maxdepth 3 -name cefclient.app -print -quit
  exit
fi

dest="$cache/$ver"
fetch _minimal "$(pinned 2)" "$dest"
lib="$dest/lib/libcef_dll_wrapper.a"
if [ ! -f "$lib" ]; then
  tmp="$(mktemp -d "$dest/build.XXXXXX")"
  echo "building libcef_dll_wrapper (log: $dest/wrapper-build.log)" >&2
  if ! { cmake -S "$dest" -B "$tmp" -DPROJECT_ARCH=arm64 -DCMAKE_BUILD_TYPE=Release \
           -DCMAKE_OSX_DEPLOYMENT_TARGET=$min &&
         cmake --build "$tmp" --target libcef_dll_wrapper -j "$(sysctl -n hw.ncpu)"; } >"$tmp/build.log" 2>&1; then
    cp "$tmp/build.log" "$dest/wrapper-build.log"
    echo "error: wrapper build failed, see $dest/wrapper-build.log" >&2
    exit 1
  fi
  cp "$tmp/build.log" "$dest/wrapper-build.log"
  mkdir -p "$dest/lib"
  cp "$tmp/libcef_dll_wrapper/libcef_dll_wrapper.a" "$tmp/wrapper.a"
  mv -f "$tmp/wrapper.a" "$lib"
  rm -rf "$tmp"
  tmp=""
fi
echo "$dest"
