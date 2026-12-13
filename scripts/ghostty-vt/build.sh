#!/usr/bin/env bash
# Builds libghostty-vt as GhosttyVt.xcframework (macOS arm64 only) from the pin in scripts/ghostty-vt/pin (ADR 0049,
# #1384), zips it and prints the zip's SwiftPM checksum. Only a pin bump runs this: contributors and CI download the
# published zip through PercolatorCore's `binaryTarget(url:checksum:)`. Bump steps: docs/internals/ghostty-vt.md.
#
# Usage:
#   scripts/ghostty-vt/build.sh             build, zip, print `url:` and `checksum:`
#   scripts/ghostty-vt/build.sh --publish   also upload the zip to the release `deps/ghostty-vt-<version>` of $GH_REPO
#                                           (default hsousa/percolator): a prerelease, never latest (the update feed
#                                           follows latest, the beta feed the newest `mac/*`). A release already
#                                           holding the asset is never replaced: Package.swift pins its checksum.
#
# Needs: zig >= the pin's GHOSTTY_VT_ZIG, git, xcodebuild, lipo, ditto, shasum (+ gh for --publish).
# Env: PERCOLATOR_GHOSTTY_VT_CACHE (default ~/Library/Caches/percolator-ghostty-vt: source, zig caches, output).
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
publish=0
case "${1:-}" in
  "") ;;
  --publish) publish=1 ;;
  *) echo "usage: $0 [--publish]" >&2; exit 2 ;;
esac

# shellcheck source=pin
. "$here/pin"
: "${GHOSTTY_VT_VERSION:?no GHOSTTY_VT_VERSION in the pin}" "${GHOSTTY_VT_COMMIT:?no GHOSTTY_VT_COMMIT in the pin}"
: "${GHOSTTY_VT_ZIG:?no GHOSTTY_VT_ZIG in the pin}"
repo="${GH_REPO:-hsousa/percolator}"
tag="deps/ghostty-vt-$GHOSTTY_VT_VERSION"
asset="GhosttyVt.xcframework.zip"
cache="${PERCOLATOR_GHOSTTY_VT_CACHE:-$HOME/Library/Caches/percolator-ghostty-vt}"
src="$cache/src-$GHOSTTY_VT_COMMIT"
prefix="$cache/out-$GHOSTTY_VT_COMMIT"
stage="$cache/stage-$GHOSTTY_VT_COMMIT"
die() { echo "error: $*" >&2; exit 1; }

command -v zig > /dev/null || die "zig not found: install zig >= $GHOSTTY_VT_ZIG (brew install zig)"
zig_version="$(zig version)"
zig_release="${zig_version%%[-+]*}"  # 0.17.0-dev.123+abc predates 0.17.0
[[ "$(printf '%s\n%s\n' "$GHOSTTY_VT_ZIG" "$zig_release" | sort -V | head -1)" == "$GHOSTTY_VT_ZIG" ]] &&
  { [[ "$zig_release" != "$GHOSTTY_VT_ZIG" || "$zig_version" == "$zig_release" ]]; } ||
  die "zig $zig_version is older than the pin's $GHOSTTY_VT_ZIG"

# The source at exactly the pinned commit (a fresh shallow fetch; a checkout of another commit is never reused).
if [[ "$(git -C "$src" rev-parse HEAD 2> /dev/null || true)" != "$GHOSTTY_VT_COMMIT" ]]; then
  rm -rf "$src"
  mkdir -p "$src"
  git -C "$src" init -q
  git -C "$src" fetch -q --depth 1 https://github.com/ghostty-org/ghostty "$GHOSTTY_VT_COMMIT"
  git -C "$src" checkout -q --detach FETCH_HEAD
fi
[[ "$(git -C "$src" rev-parse HEAD)" == "$GHOSTTY_VT_COMMIT" ]] || die "fetched $(git -C "$src" rev-parse HEAD), not the pin"
upstream_zig="$(sed -n 's/.*minimum_zig_version = "\(.*\)".*/\1/p' "$src/build.zig.zon")"
[[ "$upstream_zig" == "$GHOSTTY_VT_ZIG" ]] ||
  die "upstream needs zig $upstream_zig but the pin says $GHOSTTY_VT_ZIG: fix GHOSTTY_VT_ZIG in $here/pin"

# The version comes from the pin, not git (a shallow fetch has no tags): ghostty_build_info reports it, and
# GhosttyVtSmokeTests checks it against the pin.
echo "building libghostty-vt $GHOSTTY_VT_VERSION ($GHOSTTY_VT_COMMIT) with zig $zig_version"
rm -rf "$prefix"
(cd "$src" && ZIG_LOCAL_CACHE_DIR="$cache/zig-cache" ZIG_GLOBAL_CACHE_DIR="$cache/zig-global-cache" \
  zig build -Demit-lib-vt -Demit-xcframework=true -Doptimize=ReleaseFast \
  -Dlib-version-string="$GHOSTTY_VT_VERSION" --prefix "$prefix")

upstream="$prefix/lib/ghostty-vt.xcframework"
[[ -d "$upstream" ]] || die "zig built no $upstream"
# Its macOS slice only, arm64 only (macOS 27 runs on Apple silicon only), named for the binary target.
slice="$(find "$upstream" -maxdepth 1 -type d -name 'macos-*' | head -1)"
[[ -n "$slice" ]] || die "no macOS slice in $upstream"
lib="$(find "$slice" -maxdepth 1 -name '*.a' | head -1)"
[[ -n "$lib" && -d "$slice/Headers" ]] || die "no static library or Headers in $slice"
rm -rf "$stage"
mkdir -p "$stage/lib"
if [[ "$(lipo -archs "$lib")" == arm64 ]]; then
  cp "$lib" "$stage/lib/libghostty-vt.a"
else
  lipo "$lib" -thin arm64 -output "$stage/lib/libghostty-vt.a" || die "no arm64 slice in $lib ($(lipo -archs "$lib"))"
fi
[[ "$(lipo -archs "$stage/lib/libghostty-vt.a")" == arm64 ]] || die "the staged archive is not arm64 only"
xcodebuild -create-xcframework -library "$stage/lib/libghostty-vt.a" -headers "$slice/Headers" \
  -output "$stage/GhosttyVt.xcframework" > /dev/null
(cd "$stage" && ditto -c -k --keepParent GhosttyVt.xcframework "$asset")
checksum="$(shasum -a 256 "$stage/$asset" | cut -d' ' -f1)"  # what `swift package compute-checksum` prints

echo "zip: $stage/$asset ($(du -h "$stage/$asset" | cut -f1 | tr -d ' '))"
echo "url: https://github.com/$repo/releases/download/$tag/$asset"
echo "checksum: $checksum"
((publish)) || exit 0

# shellcheck source=../github-release.sh
. "$here/../github-release.sh"
found="$(gh_releases_tagged "$repo" "$tag")" || die "can't list the releases of $repo"
if [[ -z "$found" ]]; then
  echo "creating the release $tag (prerelease, not latest)"
  gh_retry "$GH" release create "$tag" --repo "$repo" --prerelease --latest=false \
    --title "libghostty-vt $GHOSTTY_VT_VERSION (build dependency)" \
    --notes "libghostty-vt $GHOSTTY_VT_VERSION (upstream ghostty-org/ghostty vt-$GHOSTTY_VT_VERSION, $GHOSTTY_VT_COMMIT), macOS arm64, built by scripts/ghostty-vt/build.sh. PercolatorCore's GhosttyVt binary target downloads it. Not an app release." \
    > /dev/null || die "creating the release $tag failed"
  found="$(gh_releases_tagged "$repo" "$tag")" || die "can't list the releases of $repo"
fi
read -r id draft <<< "$(head -1 <<< "$found")"
[[ "$draft" == false ]] || die "$tag is a draft release: its download URL 404s for everyone else. Publish it by hand first."
listed="$(gh_release_assets "$repo" "$id")" || die "can't list the assets of $tag"
read -r _ state digest <<< "$(awk -v n="$asset" '$1 == n' <<< "$listed" | head -1)" || true
if [[ "${state:-}" == uploaded ]]; then
  [[ "$digest" == "sha256:$checksum" ]] && { echo "$asset is already on $tag"; exit 0; }
  die "$tag already holds $asset with ${digest:-no digest}; Package.swift pins that one. Never replace it: bump the pin."
fi
manifest="$(mktemp)"
trap 'rm -f "$manifest"' EXIT
echo "$checksum $asset" > "$manifest"
gh_upload_assets "$repo" "$tag" "$id" "$stage" "$manifest"
echo "published $asset to $tag"
