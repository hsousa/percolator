#!/usr/bin/env bash
# Build percolatord and percolator-pty-helper for this Xcode configuration, embed them in the app bundle and write the
# daemon's LaunchAgent plist. The helper gives every terminal a controlling terminal; percolatord looks for it next to
# itself (Contents/Helpers), and terminals fail to start without it.
# Debug builds percolatord in SwiftPM debug mode, so it defaults to ~/.percolator-dev like the Debug app.
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

case "$CONFIGURATION" in
  Debug) swift_configuration=debug ;;
  Release) swift_configuration=release ;;
  *) echo "error: unsupported configuration $CONFIGURATION" >&2; exit 1 ;;
esac

package="$SRCROOT/../../packages/PercolatorCore"
scratch="$DERIVED_FILE_DIR/percolatord-build"
executables=(percolatord percolator-pty-helper)
# One build: `--product` takes only one value (the last wins), and the package holds just these two executables.
swift build -c "$swift_configuration" --package-path "$package" --scratch-path "$scratch"
bin="$(swift build -c "$swift_configuration" --package-path "$package" --scratch-path "$scratch" --show-bin-path)"

contents="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH"
mkdir -p "$contents/Helpers" "$contents/Library/LaunchAgents"
for product in "${executables[@]}"; do
  cp -f "$bin/$product" "$contents/Helpers/$product"
  if [[ "${CODE_SIGNING_ALLOWED:-NO}" == "YES" && -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]]; then
    codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --timestamp=none "$contents/Helpers/$product"
  fi
done

plist="$contents/Library/LaunchAgents/$PERCOLATOR_DAEMON_LABEL.plist"
cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$PERCOLATOR_DAEMON_LABEL</string>
  <key>BundleProgram</key>
  <string>Contents/Helpers/percolatord</string>
  <key>AssociatedBundleIdentifiers</key>
  <array>
    <string>$PRODUCT_BUNDLE_IDENTIFIER</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key>
    <false/>
  </dict>
  <key>ThrottleInterval</key>
  <integer>2</integer>
</dict>
</plist>
PLIST
plutil -lint "$plist"
