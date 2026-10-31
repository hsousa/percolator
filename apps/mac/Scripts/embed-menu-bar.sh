#!/usr/bin/env bash
# Embed the menu bar helper (#110), built by the PercolatorMenuBar target for this configuration, at
# Contents/Helpers/<PERCOLATOR_MENU_BAR_NAME>.app next to percolatord, which runs it (`--menu-bar`, embed-daemon.sh).
# A script rather than an XcodeGen `embed: true` copy phase: that phase names the product by its Debug PRODUCT_NAME in
# every configuration. The helper's own build signed it; the copy keeps that signature and the app's seal covers it.
set -euo pipefail

: "${PERCOLATOR_MENU_BAR_NAME:?}"
source="$BUILT_PRODUCTS_DIR/$PERCOLATOR_MENU_BAR_NAME.app"
helpers="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
destination="$helpers/$PERCOLATOR_MENU_BAR_NAME.app"

if [[ ! -d "$source" ]]; then
  echo "error: the menu bar helper wasn't built at $source" >&2
  exit 1
fi
mkdir -p "$helpers"
rm -rf "$destination"
ditto "$source" "$destination"
if [[ "${CODE_SIGNING_ALLOWED:-NO}" == "YES" ]]; then
  codesign --verify --strict "$destination"
fi
