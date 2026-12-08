#!/usr/bin/env bash
# Render the GitHub social preview (#1189): resources/brand/Percolator-social.png, 1280x640, committed output. The icon,
# name and pitch on the left over the icon background's deep end (as website/public/og.png), the dark Mac window capture
# on the right, bleeding off the edge. Light by default (the website's default appearance: white, ink text, teal-700
# tagline); `dark` = the roast background and the dark capture, written to Percolator-social-dark.png. Both are the
# README banner. Rerun after the icon, pitch or captures change, then upload it in the repo's
# Settings > General > Social preview (GitHub has no API for it). Needs ImageMagick 7 (`magick`) and the SF Pro fonts
# (developer.apple.com/fonts).
#
# Usage: resources/brand/render-social.sh [light|dark]
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
root=$(cd -- "$here/../.." && pwd)
icon="$here/Percolator-1024.png"
appearance=${1:-light}
case "$appearance" in
  # Tokens from website/src/styles/tokens.css.
  light) background="#ffffff" title="#0c1a1c" pitch="#4b5d60" footnote="#4b5d60" shadow="#08282a" opacity=28 ;;
  dark) background="#071619" title="#ffffff" pitch="#B7C7C9" footnote="#7F9496" shadow="#000000" opacity=60 ;;  # --roast-900
  *) echo "usage: render-social.sh [light|dark]" >&2; exit 2 ;;
esac
capture="$root/website/src/assets/captures/mac-window-$appearance.webp"
out="$here/Percolator-social.png"
# The README banner's dark-mode twin; the social preview upload is always the light file.
[[ "$appearance" == dark ]] && out="$here/Percolator-social-dark.png"
bold=/Library/Fonts/SF-Pro-Display-Bold.otf
regular=/Library/Fonts/SF-Pro-Display-Regular.otf

command -v magick > /dev/null || { echo "render-social: magick not found (brew install imagemagick)" >&2; exit 1; }
for f in "$icon" "$capture" "$bold" "$regular"; do
  [[ -f "$f" ]] || { echo "render-social: missing $f" >&2; exit 1; }
done

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# The capture at 820 wide (2560x1520 -> 820x487), rounded corners, a soft shadow.
magick "$capture" -resize 820x \
  \( +clone -alpha extract -fill black -colorize 100 -fill white -draw "roundrectangle 0,0 819,486 16,16" \) \
  -alpha off -compose CopyOpacity -composite "$tmp/window.png"
magick "$tmp/window.png" \( +clone -background "$shadow" -shadow ${opacity}x18+0+12 \) +swap -background none -layers merge +repage \
  "$tmp/window-shadow.png"

magick -size 1280x640 "xc:$background" \
  \( "$icon" -resize 132x132 \) -geometry +64+128 -composite \
  -font "$bold" -pointsize 64 -fill "$title" -annotate +64+340 "Percolator" \
  -font "$regular" -pointsize 27 -fill "$pitch" \
  -annotate +66+400 "A native agentic IDE" -annotate +66+438 "for macOS and iOS." \
  -font "$regular" -pointsize 21 -fill "$footnote" -annotate +66+520 "Open source · MIT" \
  "$tmp/window-shadow.png" -geometry +470+64 -composite \
  -strip "$out"
echo "render-social: wrote ${out#"$root"/}"
