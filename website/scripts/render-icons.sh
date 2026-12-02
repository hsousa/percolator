#!/usr/bin/env bash
# Render the site's icon assets from resources/Percolator.icon into website/public/ (committed output; rerun after the
# icon changes). Needs Xcode's Icon Composer (`ictool`), `sips` and `cwebp` (Homebrew `webp`): macOS only.
#
#   favicon-32.png, favicon-192.png   macOS rendition (rounded, transparent corners)
#   mark-64.webp                      macOS rendition, lossless WebP: the nav and notification mark (28 pt at 2x)
#   apple-touch-icon.png (180)        iOS rendition (full-bleed square: iOS applies its own mask)
#   og.png (1200x630)                 macOS rendition centred on the icon's background colour
#
# Usage: website/scripts/render-icons.sh
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
root=$(cd -- "$here/../.." && pwd)
icon="$root/resources/Percolator.icon"
public="$root/website/public"
og_background=071619  # --roast-900, the icon background's deep end

ictool=""
for candidate in "$(xcode-select -p 2>/dev/null)/Applications/Icon Composer.app/Contents/Executables/ictool" \
  "/Applications/Icon Composer.app/Contents/Executables/ictool"; do
  [[ -x "$candidate" ]] && { ictool=$candidate; break; }
done
[[ -n "$ictool" ]] || { echo "render-icons: ictool not found (Xcode's Icon Composer)" >&2; exit 1; }
command -v cwebp > /dev/null || { echo "render-icons: cwebp not found (brew install webp)" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

render() { # render <platform> <file>
  "$ictool" "$icon" --export-image --output-file "$2" --platform "$1" --rendition Default \
    --width 1024 --height 1024 --scale 1 > /dev/null
  [[ -s "$2" ]] || { echo "render-icons: ictool wrote no $1 image" >&2; exit 1; }
}
resize() { sips --resampleHeightWidth "$2" "$2" "$1" --out "$3" > /dev/null; }

render macOS "$tmp/mac.png"
render iOS "$tmp/ios.png"
mkdir -p "$public"
resize "$tmp/mac.png" 32 "$public/favicon-32.png"
resize "$tmp/mac.png" 192 "$public/favicon-192.png"
resize "$tmp/mac.png" 64 "$tmp/mark-64.png"
cwebp -quiet -lossless -exact -z 9 "$tmp/mark-64.png" -o "$public/mark-64.webp"
resize "$tmp/ios.png" 180 "$public/apple-touch-icon.png"
resize "$tmp/mac.png" 420 "$tmp/og-icon.png"
# sips logs the pad colour's CGColor on stderr: keep it only for a failure.
sips --padToHeightWidth 630 1200 --padColor "$og_background" "$tmp/og-icon.png" --out "$public/og.png" \
  > /dev/null 2> "$tmp/sips.log" || { cat "$tmp/sips.log" >&2; exit 1; }
echo "render-icons: wrote favicon-32.png favicon-192.png mark-64.webp apple-touch-icon.png og.png to website/public/"
