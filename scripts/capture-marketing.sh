#!/usr/bin/env bash
# Regenerate every product image of the website and the App Store (#1185) from the real apps on the demo world
# (fixtures/demo-world.json). One run:
#   Mac     MarketingCaptureUITests in the Tart VM lane (the xcodebuild shim routes it; XCSLOT_VM_DISPLAY=1440x900pt =
#           a 2880x1800 retina screen; no screen of this Mac taken): the #1182 demo scene, light and dark.
#   iPhone  IPhoneCaptureUITests on this checkout's private simulator (PERCOLATOR_IOS_DEVICE_TYPE, default
#           iPhone 17 Pro Max = the 6.9" App Store size), the #485 demo with its bar hidden, status bar at 9:41
#           (the --ui-ios harness sets it: POST /simulators/<udid>/look).
# Then exports the attachments and writes, per website/captures.json (named crops, defined once: a UI change = re-run):
#   website/src/assets/captures/<name>-<light|dark>.webp   site images (Astro makes AVIF/WebP srcsets, Capture.astro)
#   build/app-store/{mac,iphone}/<n>-<name>.png            App Store screenshots (Mac 2880x1800, iPhone native)
#
# Usage:
#   scripts/capture-marketing.sh               both apps
#   scripts/capture-marketing.sh --mac|--ios   one app (the other's site images stay)
#   scripts/capture-marketing.sh --from <dir>  no runs: re-crop a run's folder (<dir>/raw, else its mac/ios.xcresult;
#                                              the apps it holds unless --mac/--ios)
#
# Needs: Tart + this Xcode's golden image (docs/ui-tests-vm.md) and an xcslot with XCSLOT_VM_DISPLAY (#1185), sips,
# cwebp (Homebrew webp), magick (Homebrew imagemagick; `popover` crops only). Output folder per run: .build/capture/<stamp>-<all|mac|ios>/ (raw PNGs, result bundles, logs; newest
# PERCOLATOR_CAPTURE_KEEP (3) kept, scripts/retention.sh).
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)
# shellcheck source=retention.sh
source "$root/scripts/retention.sh"
# Overridable for scripts/tests/test-capture-marketing.sh only.
config=${CAPTURE_CONFIG:-$root/website/captures.json}
site=${CAPTURE_SITE:-$root/website/src/assets/captures}
store=${CAPTURE_STORE:-$root/build/app-store}

mac=1
ios=1
apps_given=0
from=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --mac) ios=0; apps_given=1 ;;
    --ios) mac=0; apps_given=1 ;;
    --from) from=${2:?--from needs a folder}; shift ;;
    *) echo "Usage: scripts/capture-marketing.sh [--mac|--ios] [--from <dir>]" >&2; exit 2 ;;
  esac
  shift
done
command -v cwebp > /dev/null || { echo "capture-marketing: needs cwebp (brew install webp)" >&2; exit 1; }

# value <key path>: a value of captures.json (plutil reads JSON; an array's `raw` is its count).
value() { plutil -extract "$1" raw -o - "$config"; }

# export_attachments <xcresult> <raw dir>: every attachment, renamed to its attachment name (`mac-hero-light.png`).
export_attachments() {
  local bundle=$1 raw=$2 out
  out=$(mktemp -d)
  xcrun xcresulttool export attachments --path "$bundle" --output-path "$out" > /dev/null
  local attachments t=0 a file name
  # The manifest is a JSON array of tests, each with `attachments` (exportedFileName, suggestedHumanReadableName =
  # `<name>_<n>_<uuid>.png`).
  while plutil -extract "$t" raw -o - "$out/manifest.json" > /dev/null 2>&1; do
    attachments=$(plutil -extract "$t.attachments" raw -o - "$out/manifest.json" 2> /dev/null || echo 0)
    for ((a = 0; a < attachments; a++)); do
      file=$(plutil -extract "$t.attachments.$a.exportedFileName" raw -o - "$out/manifest.json")
      name=$(plutil -extract "$t.attachments.$a.suggestedHumanReadableName" raw -o - "$out/manifest.json")
      name=${name%%_[0-9]*}
      name=${name%.png}
      name=${name%.json}
      [[ "$name" == mac-* || "$name" == ios-* ]] || continue
      # A frame (attachFrame, `.json`) keeps its extension; every other attachment is a PNG.
      if [[ "$file" == *.json ]]; then cp "$out/$file" "$raw/$name.json"; else cp "$out/$file" "$raw/$name.png"; fi
    done
    t=$((t + 1))
  done
  rm -rf "$out"
}

# crop <src png> <dst png> <x y w h in points> <scale>
crop() {
  local src=$1 dst=$2 x=$(($3 * $7)) y=$(($4 * $7)) w=$(($5 * $7)) h=$(($6 * $7)) size width height
  read -r width height <<< "$(sips -g pixelWidth -g pixelHeight "$src" | awk '/pixel/ {printf "%s ", $2}')"
  if ((x + w > width || y + h > height)); then
    echo "capture-marketing: cannot crop $src ($width x $height) to $w x $h at $x,$y: outside the capture" >&2
    exit 1
  fi
  sips -c "$h" "$w" --cropOffset "$y" "$x" "$src" --out "$dst" > /dev/null
  size=$(sips -g pixelWidth -g pixelHeight "$dst" | awk '/pixel/ {printf "%s ", $2}')
  if [[ "$size" != "$w $h " ]]; then
    # sips skips a crop that ends exactly on the bottom or right edge (keeps the whole image): pad one pixel on every
    # side (centred), then crop the same pixels one in.
    sips --padToHeightWidth $((height + 2)) $((width + 2)) "$src" --out "$dst.pad.png" > /dev/null
    sips -c "$h" "$w" --cropOffset $((y + 1)) $((x + 1)) "$dst.pad.png" --out "$dst" > /dev/null
    rm -f "$dst.pad.png"
    size=$(sips -g pixelWidth -g pixelHeight "$dst" | awk '/pixel/ {printf "%s ", $2}')
    [[ "$size" == "$w $h " ]] || { echo "capture-marketing: cannot crop $src to $w x $h at $x,$y (got $size)" >&2; exit 1; }
  fi
}

# popover <src png> <frame json> <dst png> <scale> <top|left>: the popover alone, cut out by its own shape (#1223). The
# crop is its accessibility frame (attachFrame: points, top-left origin): the popover's window, whose glass body sits
# 13 pt in on every side (the system's shadow room). The arrow stands in the 13 of the named side (#1584): `top` centred,
# `left` at the frame's `anchorY`, the row it points at. The alpha is that body (a rounded rect, macOS 27's 19 pt corner)
# plus the arrow (10.5 pt tall, 1:1 sides from a 25 pt neck to a round tip, filleted into the body; measured off the 2x
# capture), so the page draws the shadow and margin around the real shape. Transparent outside; the glass inside keeps
# what it shows.
popover() {
  local src=$1 frame=$2 dst=$3 s=$4 side=$5 anchor=0 x y w h geometry X Y W H body arrow
  command -v magick > /dev/null || { echo "capture-marketing: a popover crop needs ImageMagick (brew install imagemagick)" >&2; exit 1; }
  read -r x y w h <<< "$(plutil -extract x raw -o - "$frame") $(plutil -extract y raw -o - "$frame") \
$(plutil -extract width raw -o - "$frame") $(plutil -extract height raw -o - "$frame")"
  if [[ "$side" == left ]]; then
    anchor=$(plutil -extract anchorY raw -o - "$frame" 2> /dev/null) || { echo "capture-marketing: no anchorY in $frame (a left arrow's row)" >&2; exit 1; }
  fi
  # Pixels, then the mask's two drawing commands (points x scale; pixel centres, so a shape's far edge is -1).
  geometry=$(awk -v x="$x" -v y="$y" -v w="$w" -v h="$h" -v s="$s" -v side="$side" -v anchor="$anchor" '
    # A point of the arrow: `along` its side from its middle, `out` from the body.
    function at(along, out) { return side == "left" ? sprintf("%.2f,%.2f", m - out * s, c + along * s) : sprintf("%.2f,%.2f", c + along * s, m - out * s) }
    BEGIN {
    X = int(x * s + 0.5); Y = int(y * s + 0.5); W = int(w * s + 0.5); H = int(h * s + 0.5)
    m = 13 * s; r = 19 * s; b = H - m; c = side == "left" ? (anchor - y) * s : W / 2
    printf "%d %d %d %d\n", X, Y, W, H
    printf "roundrectangle %.2f,%.2f %.2f,%.2f %.2f,%.2f\n", m, m, W - m - 1, b - 1, r, r
    printf "path %cM %s Q %s %s L %s Q %s %s L %s Q %s %s Z%c\n", 39, at(-17, 0), at(-13.5, 0), at(-12.5, 0.5),
      at(-2.5, 9.5), at(0, 11.5), at(2.5, 9.5), at(12.5, 0.5), at(13.5, 0), at(17, 0), 39
  }')
  read -r X Y W H <<< "$(sed -n 1p <<< "$geometry")"
  body=$(sed -n 2p <<< "$geometry")
  arrow=$(sed -n 3p <<< "$geometry")
  magick "$src" -crop "${W}x${H}+${X}+${Y}" +repage \
    \( -size "${W}x${H}" xc:black -fill white -draw "$body" -draw "$arrow" -blur 0x0.6 \) \
    -alpha off -compose copyopacity -composite "$dst"
}

write_site() { # write_site <raw dir> <prefix mac|ios>
  local raw=$1 prefix=$2 count i name source rect scale appearance src tmp frame
  count=$(value "site.$prefix")
  mkdir -p "$site"
  tmp=$(mktemp -d)
  for ((i = 0; i < count; i++)); do
    name=$(value "site.$prefix.$i.name")
    source=$(value "site.$prefix.$i.from")
    scale=$(value "site.$prefix.$i.scale" 2> /dev/null || echo 2)
    for appearance in light dark; do
      src="$raw/$prefix-$source-$appearance.png"
      [[ -f "$src" ]] || { echo "capture-marketing: missing capture $src (state $source)" >&2; exit 1; }
      if plutil -extract "site.$prefix.$i.rect" raw -o - "$config" > /dev/null 2>&1; then
        crop "$src" "$tmp/crop.png" "$(value "site.$prefix.$i.rect.0")" "$(value "site.$prefix.$i.rect.1")" \
          "$(value "site.$prefix.$i.rect.2")" "$(value "site.$prefix.$i.rect.3")" "$scale"
        src="$tmp/crop.png"
      elif plutil -extract "site.$prefix.$i.popover" raw -o - "$config" > /dev/null 2>&1; then
        frame="$raw/$prefix-$(value "site.$prefix.$i.popover")-$appearance.json"
        [[ -f "$frame" ]] || { echo "capture-marketing: missing frame $frame" >&2; exit 1; }
        popover "$src" "$frame" "$tmp/crop.png" "$scale" "$(value "site.$prefix.$i.arrow" 2> /dev/null || echo top)"
        src="$tmp/crop.png"
      fi
      cwebp -quiet -lossless -z 9 "$src" -o "$site/$name-$appearance.webp"
    done
    echo "site: $name"
  done
  rm -rf "$tmp"
}

write_store() { # write_store <raw dir> <prefix mac|ios> <folder>
  local raw=$1 prefix=$2 folder=$3 count i name source
  count=$(value "appStore.$prefix")
  rm -rf "${store:?}/$folder"
  mkdir -p "$store/$folder"
  for ((i = 0; i < count; i++)); do
    name=$(value "appStore.$prefix.$i")
    source="$raw/$prefix-$name.png"
    [[ -f "$source" ]] || { echo "capture-marketing: missing capture $source" >&2; exit 1; }
    cp "$source" "$store/$folder/$((i + 1))-$name.png"
  done
  echo "app store: $store/$folder ($count)"
}

if [[ -n "$from" ]]; then
  work=$(cd -- "$from" && pwd)
  # A run's folder keeps its result bundles: export again when raw/ is gone (or was never made).
  if [[ ! -d "$work/raw" ]]; then
    mkdir -p "$work/raw"
    for bundle in "$work/mac.xcresult" "$work/ios.xcresult"; do
      [[ -d "$bundle" ]] && export_attachments "$bundle" "$work/raw"
    done
  fi
  # No --mac/--ios: the apps the folder holds (a `--mac` run has no iPhone captures).
  if [[ $apps_given -eq 0 ]]; then
    compgen -G "$work/raw/mac-*.png" > /dev/null || mac=0
    compgen -G "$work/raw/ios-*.png" > /dev/null || ios=0
    [[ $mac -eq 1 || $ios -eq 1 ]] || { echo "capture-marketing: no captures in $work/raw" >&2; exit 1; }
  fi
else
  keep=$(retention_keep PERCOLATOR_CAPTURE_KEEP "$RETENTION_CAPTURE_DEFAULT") || exit 2
  apps=all
  [[ $ios -eq 0 ]] && apps=mac
  [[ $mac -eq 0 ]] && apps=ios
  work="$root/.build/capture/$(date +%Y%m%d-%H%M%S)-$apps"
  mkdir -p "$work/raw"
  # This run counts as one of the kept (the daemon's disk.disposable rule keeps the same count).
  stale_capture_runs "$root/.build/capture" "$keep" | prune_stale
  if [[ $mac -eq 1 ]]; then
    echo "== Mac (VM lane)"
    XCSLOT_VM_DISPLAY=1440x900pt TEST_RUNNER_PERCOLATOR_CAPTURE=1 xcodebuild test \
      -project "$root/apps/mac/Percolator.xcodeproj" -scheme Percolator -destination 'platform=macOS' \
      -skipPackagePluginValidation -only-testing:PercolatorMacUITests/MarketingCaptureUITests \
      -resultBundlePath "$work/mac.xcresult" > "$work/mac.log" 2>&1 \
      || { echo "capture-marketing: the Mac run failed ($work/mac.log)" >&2; exit 1; }
    export_attachments "$work/mac.xcresult" "$work/raw"
  fi
  if [[ $ios -eq 1 ]]; then
    echo "== iPhone (simulator)"
    device=${PERCOLATOR_IOS_DEVICE_TYPE:-iPhone 17 Pro Max}
    # 9:41 and the appearance: the suite asks the harness (`look`) for its own simulator, never `simctl booted`.
    PERCOLATOR_IOS_DEVICE_TYPE="$device" TEST_RUNNER_PERCOLATOR_CAPTURE=1 "$root/scripts/test.sh" --ui-ios \
      -only-testing:PercolatorCompanionUITests/IPhoneCaptureUITests -resultBundlePath "$work/ios.xcresult" \
      > "$work/ios.log" 2>&1 || { echo "capture-marketing: the iPhone run failed ($work/ios.log)" >&2; exit 1; }
    export_attachments "$work/ios.xcresult" "$work/raw"
  fi
fi

[[ $mac -eq 1 ]] && { write_site "$work/raw" mac; write_store "$work/raw" mac mac; }
[[ $ios -eq 1 ]] && { write_site "$work/raw" ios; write_store "$work/raw" ios iphone; }
echo "capture-marketing: done ($work)"
