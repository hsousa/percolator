#!/usr/bin/env bash
# Put the Safari extension's scripts into its bundle (#1710), before Xcode signs it.
set -euo pipefail
case "$CONFIGURATION" in
  Debug) configuration=debug ;;
  Release) configuration=release ;;
  *) echo "error: unsupported configuration $CONFIGURATION" >&2; exit 1 ;;
esac
"$SRCROOT/../../scripts/safari-extension.sh" "$configuration" "$MARKETING_VERSION" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
