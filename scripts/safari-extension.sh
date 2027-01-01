#!/usr/bin/env bash
# Put together the scripts of the Safari issue extension (#1710, ADR 0077): helpers/safari-extension, the Chromium extension's
# content.js and icons, and the shared scripts of helpers/issue-section, into the extension's Resources folder (a build phase
# of apps/mac's PercolatorSafari target).
# Usage: scripts/safari-extension.sh debug|release <version> <Resources folder>   (only its own files are replaced)
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)
usage() { sed -n '5s/^# //p' "${BASH_SOURCE[0]}" >&2; exit 64; }
[[ $# -eq 3 ]] || usage
case "$1" in
  debug) name="Percolator Dev" ;;
  release) name="Percolator" ;;
  *) usage ;;
esac
[[ "$2" =~ ^[0-9]+(\.[0-9]+){0,3}$ ]] || { echo "safari-extension: '$2' is no version" >&2; exit 1; }
source="$root/helpers/safari-extension"
chromium="$root/helpers/chromium-extension"
destination=$3
mkdir -p "$destination/icons"
cp "$source/background.js" "$chromium/content.js" "$root"/helpers/issue-section/{github,section}.js "$destination/"
cp "$chromium"/icons/*.png "$destination/icons/"
sed -e "s|__NAME__|$name|" -e "s|__VERSION__|$2|" "$source/manifest.json" > "$destination/manifest.json"
plutil -convert json -o /dev/null "$destination/manifest.json"
