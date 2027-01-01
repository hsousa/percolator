#!/usr/bin/env bash
# Put together the issue extension for Chromium browsers (#1709, ADR 0076): helpers/chromium-extension plus the shared
# scripts of helpers/issue-section, as the folder a browser loads. The Mac app ships it (apps/mac/Scripts/embed-daemon.sh).
# `version_name` ends in a hash of the files, so the app knows an extension loaded from an older copy.
# Usage: scripts/chromium-extension.sh debug|release <version> <destination folder>   (the folder is replaced)
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)
usage() { sed -n '5s/^# //p' "${BASH_SOURCE[0]}" >&2; exit 64; }
[[ $# -eq 3 ]] || usage
case "$1" in
  debug) name="Percolator Dev" ;;
  release) name="Percolator" ;;
  *) usage ;;
esac
# Chromium takes one to four numbers.
[[ "$2" =~ ^[0-9]+(\.[0-9]+){0,3}$ ]] || { echo "chromium-extension: '$2' is no version" >&2; exit 1; }
source="$root/helpers/chromium-extension"
destination=$3
# Only ever replaces a folder of its own.
if [[ -e "$destination" && ! -f "$destination/manifest.json" ]]; then
  echo "chromium-extension: $destination exists and is no extension" >&2
  exit 1
fi
rm -rf "$destination"
mkdir -p "$destination/icons"
cp "$source/background.js" "$source/content.js" "$root"/helpers/issue-section/{github,section}.js "$destination/"
cp "$source"/icons/*.png "$destination/icons/"
hash=$(cd "$destination" && cat background.js content.js github.js section.js "$source/manifest.json" | shasum -a 256 | cut -c1-8)
sed -e "s|__NAME__|$name|" -e "s|__VERSION__|$2|" -e "s|__VERSION_NAME__|$2 ($hash)|" \
  -e "s|__KEY__|$(tr -d '\n' < "$source/keys/$1.txt")|" "$source/manifest.json" > "$destination/manifest.json"
plutil -convert json -o /dev/null "$destination/manifest.json"
