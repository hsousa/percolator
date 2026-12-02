#!/usr/bin/env bash
# Render the GitHub social preview (#1189): resources/brand/Percolator-social.png, 1280x640, committed output. The icon,
# name and pitch on the left over the icon background's deep end (as website/public/og.png), the dark Mac window capture
# on the right, bleeding off the edge. Rerun after the icon, pitch or captures change, then upload it in the repo's
# Settings > General > Social preview (GitHub has no API for it). Needs ImageMagick 7 (`magick`) and the SF Pro fonts
# (developer.apple.com/fonts).
#
# Usage: resources/brand/render-social.sh
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
root=$(cd -- "$here/../.." && pwd)
icon="$here/Percolator-1024.png"
capture="$root/website/src/assets/captures/mac-window-dark.webp"
out="$here/Percolator-social.png"
background="#071619"  # --roast-900 (website/scripts/render-icons.sh og_background)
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
magick "$tmp/window.png" \( +clone -background black -shadow 60x18+0+12 \) +swap -background none -layers merge +repage \
  "$tmp/window-shadow.png"

magick -size 1280x640 "xc:$background" \
  \( "$icon" -resize 132x132 \) -geometry +64+128 -composite \
  -font "$bold" -pointsize 64 -fill white -annotate +64+340 "Percolator" \
  -font "$regular" -pointsize 27 -fill "#B7C7C9" \
  -annotate +66+400 "A native agentic IDE" -annotate +66+438 "for macOS and iOS." \
  -font "$regular" -pointsize 21 -fill "#7F9496" -annotate +66+520 "Open source · MIT" \
  "$tmp/window-shadow.png" -geometry +470+64 -composite \
  -strip "$out"
echo "render-social: wrote ${out#"$root"/}"
