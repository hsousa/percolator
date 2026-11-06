#!/usr/bin/env bash
# Notarizes out/PercolatorCEFHost.app (run scripts/sign.sh devid first).
# Refuses (exit 1, nothing zipped or uploaded) unless the bundle and every
# nested helper app have the hardened runtime, a Developer ID Application
# authority, a secure timestamp and a TeamIdentifier, and the bundle verifies.
# Needs a notarytool keychain profile named percolator-notary
# (xcrun notarytool store-credentials percolator-notary ...).
# Uploads the app to Apple's notary service. The notary log goes to
# out/notarize.log (gitignored); the script never prints credentials.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
app="$here/out/PercolatorCEFHost.app"
zip="$here/out/host-notarize.zip"
log="$here/out/notarize.log"
trap 'rm -f "$zip"' EXIT

fail=0
check() { # bundle
  local b="$1" info
  info="$(codesign -dvv "$b" 2>&1)" || { echo "FAIL $b: codesign -dvv failed" >&2; fail=1; return; }
  grep -E '^CodeDirectory .*flags=' <<<"$info" | grep -q 'runtime' || { echo "FAIL $b: hardened runtime flag missing" >&2; fail=1; }
  grep -q '^Authority=Developer ID Application' <<<"$info" || { echo "FAIL $b: Authority is not Developer ID Application" >&2; fail=1; }
  grep -q '^Timestamp=' <<<"$info" || { echo "FAIL $b: no secure Timestamp" >&2; fail=1; }
  grep -qE '^TeamIdentifier=[A-Z0-9]+' <<<"$info" || { echo "FAIL $b: TeamIdentifier missing" >&2; fail=1; }
}

[ -d "$app" ] || { echo "FAIL: $app not found" >&2; exit 1; }
check "$app"
while IFS= read -r -d '' h; do check "$h"; done < <(find "$app/Contents/Frameworks" -maxdepth 1 -name '*.app' -print0)
if ! codesign --verify --deep --strict "$app" 2>&1; then
  echo "FAIL $app: codesign --verify --deep --strict failed" >&2; fail=1
fi
if [ "$fail" -ne 0 ]; then
  echo "precondition checks failed: not uploading (run scripts/sign.sh devid)" >&2
  exit 1
fi

rm -f "$zip"
ditto -c -k --keepParent "$app" "$zip"
xcrun notarytool submit "$zip" --keychain-profile percolator-notary --wait 2>&1 | tee "$log"
# notarytool exits 0 even when the submission is rejected
if ! grep -q 'status: Accepted' "$log"; then
  id="$(awk '/^ *id:/ {print $2; exit}' "$log")"
  [ -z "$id" ] || xcrun notarytool log "$id" --keychain-profile percolator-notary | tee -a "$log"
  echo "notarization not accepted" >&2
  exit 1
fi
xcrun stapler staple "$app"
spctl --assess --type execute -vv "$app"
