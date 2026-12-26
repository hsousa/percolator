#!/usr/bin/env bash
# Tests for scripts/capture-marketing.sh's crop and output half (`--from <dir>`: no app runs): named crops from
# captures.json (points x scale, one ending on the image's edge), both appearances, App Store copies, and the failures.
# The runs themselves (VM and simulator UI tests) are checked by running the script. Needs sips, cwebp and magick.
# Run: scripts/tests/test-capture-marketing.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
script="$here/../capture-marketing.sh"
fixture="$here/../../website/public/og.png"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out"; fi
}
size() { sips -g pixelWidth -g pixelHeight "$1" 2> /dev/null | awk '/pixel/ {printf "%s ", $2}'; }
run() { # run <args…>: the script on the fixture config and outputs
  CAPTURE_CONFIG="$work/captures.json" CAPTURE_SITE="$work/site" CAPTURE_STORE="$work/store" "$script" "$@" > "$work/out" 2>&1
  rc=$?
}

# A 400x300 px "window" (200x150 pt at 2x) and an 1x "screen", each in light and dark.
mkdir -p "$work/run/raw"
for appearance in light dark; do
  sips -z 300 400 "$fixture" --out "$work/run/raw/mac-hero-$appearance.png" > /dev/null
  sips -z 90 120 "$fixture" --out "$work/run/raw/mac-hero-screen-$appearance.png" > /dev/null
  # A popover's window frame on the hero (points): body 13 pt in on every side, arrow in the top 13.
  printf '{"x":20.0,"y":10.0,"width":80.0,"height":60.0}' > "$work/run/raw/mac-pop-$appearance.json"
  # The same frame with its arrow in the left 13, at the row it opened from (screen y 50 = 40 in the frame).
  printf '{"x":20.0,"y":10.0,"width":80.0,"height":60.0,"anchorY":50.0}' > "$work/run/raw/mac-side-$appearance.json"
done
cat > "$work/captures.json" << 'EOF'
{
  "site": {
    "mac": [
      { "name": "whole", "from": "hero" },
      { "name": "corner", "from": "hero", "rect": [10, 20, 50, 40] },
      { "name": "edge", "from": "hero", "rect": [150, 100, 50, 50] },
      { "name": "screen", "from": "hero-screen", "rect": [0, 0, 60, 45], "scale": 1 },
      { "name": "popover", "from": "hero", "popover": "pop" },
      { "name": "side", "from": "hero", "popover": "side", "arrow": "left" }
    ]
  },
  "appStore": { "mac": ["hero-screen-light", "hero-dark"] }
}
EOF

run --mac --from "$work/run"
[[ $rc -eq 0 ]]; check "a run folder's captures crop without running the apps" $?
ok=0
for appearance in light dark; do
  [[ "$(size "$work/site/whole-$appearance.webp")" == "400 300 " ]] || ok=1
  [[ "$(size "$work/site/corner-$appearance.webp")" == "100 80 " ]] || ok=1
  [[ "$(size "$work/site/edge-$appearance.webp")" == "100 100 " ]] || ok=1
  [[ "$(size "$work/site/screen-$appearance.webp")" == "60 45 " ]] || ok=1
done
[[ $ok -eq 0 ]]; check "rects are points x scale (2 unless given), in light and dark, one ending on the edge" $?
# The edge crop has exactly the pixels of the same rect cut from a copy where it isn't on the edge (padded 10 px), both
# through the script's cwebp settings (deterministic).
sips --padToHeightWidth 320 420 "$work/run/raw/mac-hero-light.png" --out "$work/big.png" > /dev/null
sips -c 100 100 --cropOffset 210 310 "$work/big.png" --out "$work/inner.png" > /dev/null
cwebp -quiet -lossless -z 9 "$work/inner.png" -o "$work/inner.webp"
cmp -s "$work/inner.webp" "$work/site/edge-light.webp"; check "a crop ending on the edge keeps exactly its pixels (no shift)" $?
# alpha <file> <x> <y>: 0 (transparent) or 1 (opaque), rounded.
alpha() { magick "$1" -format "%[fx:round(p{$2,$3}.a)]" info:; }
ok=0
for appearance in light dark; do
  pop="$work/site/popover-$appearance.webp"
  [[ "$(size "$pop")" == "160 120 " ]] || ok=1
  # Shadow room (corners, edges), the body's rounded corner, above the body beside the arrow, below the body: transparent. The
  # body's middle, an edge's middle just inside the 13 pt, the arrow's neck above the centre: opaque.
  for transparent in "0 0" "159 119" "10 60" "28 28" "40 20" "120 20" "80 105"; do [[ $(alpha "$pop" $transparent) == 0 ]] || ok=1; done
  for opaque in "80 50" "27 60" "132 60" "80 92" "80 23" "80 14"; do [[ $(alpha "$pop" $opaque) == 1 ]] || ok=1; done
done
[[ $ok -eq 0 ]]; check "a popover is its frame (points x scale), transparent around its body and arrow" $?
ok=0
for appearance in light dark; do
  pop="$work/site/side-$appearance.webp"
  [[ "$(size "$pop")" == "160 120 " ]] || ok=1
  for transparent in "0 0" "80 14" "10 60" "14 40" "28 28"; do [[ $(alpha "$pop" $transparent) == 0 ]] || ok=1; done
  for opaque in "80 50" "27 60" "14 80" "23 80"; do [[ $(alpha "$pop" $opaque) == 1 ]] || ok=1; done
done
[[ $ok -eq 0 ]]; check "a left arrow points at the frame's anchorY" $?
[[ -f "$work/store/mac/1-hero-screen-light.png" && -f "$work/store/mac/2-hero-dark.png" ]]
check "App Store shots are copied in config order, numbered" $?

run --from "$work/run"
[[ $rc -eq 0 ]] && ! grep -q "ios" "$work/out"; check "--from without --mac/--ios crops the apps the folder holds" $?

mkdir -p "$work/empty/raw"
run --from "$work/empty"
[[ $rc -eq 1 ]] && grep -qF "no captures in $work/empty/raw" "$work/out"; check "--from an empty run folder fails" $?

touch "$work/store/mac/9-stale.png"
run --mac --from "$work/run"
[[ $rc -eq 0 && ! -e "$work/store/mac/9-stale.png" ]]; check "a run replaces the App Store folder (no stale shots)" $?

rm "$work/run/raw/mac-hero-dark.png"
run --mac --from "$work/run"
[[ $rc -eq 1 ]] && grep -qF "missing capture $work/run/raw/mac-hero-dark.png (state hero)" "$work/out"
check "a missing capture names the file and fails" $?

sips -z 300 400 "$fixture" --out "$work/run/raw/mac-hero-dark.png" > /dev/null
rm "$work/run/raw/mac-pop-dark.json"
run --mac --from "$work/run"
[[ $rc -eq 1 ]] && grep -qF "missing frame $work/run/raw/mac-pop-dark.json" "$work/out"; check "a popover without its frame fails" $?
printf '{"x":20.0,"y":10.0,"width":80.0,"height":60.0}' > "$work/run/raw/mac-pop-dark.json"

printf '{"x":20.0,"y":10.0,"width":80.0,"height":60.0}' > "$work/run/raw/mac-side-dark.json"
run --mac --from "$work/run"
[[ $rc -eq 1 ]] && grep -qF "no anchorY in $work/run/raw/mac-side-dark.json" "$work/out"; check "a left arrow without its anchor fails" $?
printf '{"x":20.0,"y":10.0,"width":80.0,"height":60.0,"anchorY":50.0}' > "$work/run/raw/mac-side-dark.json"

sed -i '' 's/\[150, 100, 50, 50\]/[150, 100, 60, 50]/' "$work/captures.json"
run --mac --from "$work/run"
[[ $rc -eq 1 ]] && grep -qF "cannot crop" "$work/out"; check "a rect outside the capture fails" $?

# Retention: run folders are `<stamp>-<all|mac|ios>`; the newest PERCOLATOR_CAPTURE_KEEP stay, other names never go.
# shellcheck source=../retention.sh
source "$here/../retention.sh"
for d in 20261201-000001-all 20261201-000002-mac 20261201-000003-ios 20261201-000004-all dev; do mkdir -p "$work/runs/$d"; done
stale_capture_runs "$work/runs" "$RETENTION_CAPTURE_DEFAULT" > "$work/out"
[[ "$(cat "$work/out")" == "$work/runs/20261201-000001-all" ]]; check "capture runs past the newest 3 are stale, nothing else" $?

run --bogus
[[ $rc -eq 2 ]] && grep -qF "Usage:" "$work/out"; check "an unknown flag prints the usage" $?

[[ $failures -eq 0 ]] && echo "all passed" || echo "$failures failed"
exit $((failures > 0))
