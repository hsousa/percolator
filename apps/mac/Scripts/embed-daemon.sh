#!/usr/bin/env bash
# Build percolatord, percolator-pty-helper, percolator-mcp, percolator-sim-worker, percolator-panels,
# percolator-issue-link and xcslot for this Xcode configuration, embed them in the app bundle and write the daemon's LaunchAgent plist. The pty helper gives every
# terminal a controlling terminal; percolator-mcp is the MCP server agents run for the session's browser tools (#258);
# percolator-sim-worker is the per-simulator worker (framebuffer, HID, accessibility settings; #288); percolator-panels
# is the JavaScript panel runner, Resources/bundled-panels the panels it runs (#1433, ADR 0053);
# percolator-issue-link is what a browser starts for the issue extension, Resources/browser-extension that extension
# (#1709, ADR 0076); xcslot
# (packages/PercolatorSlots) is what the daemon's xcodebuild/swift shims run (#274). percolatord looks for all of them
# next to itself (Contents/Helpers); terminals fail to start without the pty helper.
# Debug builds percolatord in SwiftPM debug mode, so it defaults to ~/.percolator-dev like the Debug app.
# With ENABLE_HARDENED_RUNTIME=YES (Release) the helpers are signed with the hardened runtime; an archive
# (ACTION=install, what `xcodebuild archive` runs, so scripts/release.sh) also gets a secure timestamp, as notarization
# requires, while a plain Release build (scripts/build.sh --release) skips it so it works offline. Debug: no runtime,
# no timestamp.
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

case "$CONFIGURATION" in
  Debug) swift_configuration=debug ;;
  Release) swift_configuration=release ;;
  *) echo "error: unsupported configuration $CONFIGURATION" >&2; exit 1 ;;
esac
# scripts/perf.sh (#626): Debug (its DEBUG test knobs and home) compiled optimized, like the app around it.
optimize=()
[[ "${PERCOLATOR_PERF_BUILD:-}" == YES && "$swift_configuration" == debug ]] && optimize=(-Xswiftc -O)
# The menu bar helper's product name (`PERCOLATOR_MENU_BAR_NAME` in Config/Percolator.xcconfig, per configuration): a missing setting fails the build.
: "${PERCOLATOR_MENU_BAR_NAME:?}"

package="$SRCROOT/../../packages/PercolatorCore"
scratch="$DERIVED_FILE_DIR/percolatord-build"
executables=(percolatord percolator-pty-helper percolator-mcp percolator-sim-worker percolator-panels percolator-issue-link)
# One build: `--product` takes only one value (the last wins). It builds these executables and `xcslot`, the leaf
# package's executable percolatord depends on.
swift build -c "$swift_configuration" ${optimize[@]+"${optimize[@]}"} --package-path "$package" --scratch-path "$scratch"
bin="$(swift build -c "$swift_configuration" ${optimize[@]+"${optimize[@]}"} --package-path "$package" --scratch-path "$scratch" --show-bin-path)"

if [[ "${ENABLE_HARDENED_RUNTIME:-NO}" == "YES" && "${ACTION:-}" == "install" ]]; then
  sign_options=(--options runtime --timestamp)
elif [[ "${ENABLE_HARDENED_RUNTIME:-NO}" == "YES" ]]; then
  sign_options=(--options runtime --timestamp=none)
else
  sign_options=(--timestamp=none)
fi

contents="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH"
mkdir -p "$contents/Helpers" "$contents/Library/LaunchAgents"
for product in "${executables[@]}" xcslot; do
  # Release (dwarf-with-dsym): each helper's dSYM beside the app's, so an archive keeps it (scripts/dsyms, #720). The
  # SwiftPM binary only maps to its object files' DWARF, which the next build replaces.
  # An unchanged binary keeps its dSYM (same UUIDs): no dsymutil on every incremental build.
  if [[ "${DEBUG_INFORMATION_FORMAT:-}" == dwarf-with-dsym && -n "${DWARF_DSYM_FOLDER_PATH:-}" ]]; then
    dsym="$DWARF_DSYM_FOLDER_PATH/$product.dSYM"
    binary_uuids=$(dwarfdump --uuid "$bin/$product" | awk '{print $2}')
    if [[ ! -d "$dsym" || "$(dwarfdump --uuid "$dsym" 2> /dev/null | awk '{print $2}')" != "$binary_uuids" ]]; then
      mkdir -p "$DWARF_DSYM_FOLDER_PATH"
      rm -rf "$dsym"
      dsymutil "$bin/$product" -o "$dsym"
    fi
  fi
  cp -f "$bin/$product" "$contents/Helpers/$product"
  if [[ "${CODE_SIGNING_ALLOWED:-NO}" == "YES" && -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]]; then
    codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" "${sign_options[@]}" "$contents/Helpers/$product"
  fi
done

# The bundled panels (packages/PercolatorCore/BundledPanels): data, so in Resources (sealed with the app), never in
# Helpers (nested code only). The daemon finds them from Helpers and mirrors them into its home. Replaced whole, so a
# panel removed from the repo leaves no copy.
mkdir -p "$contents/Resources"
rm -rf "$contents/Resources/bundled-panels"
cp -R "$package/BundledPanels" "$contents/Resources/bundled-panels"

# The issue extension a person loads in their browser (#1709), sealed with the app too.
"$SRCROOT/../../scripts/chromium-extension.sh" "$swift_configuration" "$MARKETING_VERSION" "$contents/Resources/browser-extension"

# Debug: the UI harness (packages/PercolatorCore percolator-ui-harness, built above) beside the app, never inside it,
# so a Mac UI run in the VM (products only, not .build) can boot the demo scene (#1185, MarketingCaptureUITests).
if [[ "$swift_configuration" == debug ]]; then
  cp -f "$bin/percolator-ui-harness" "$BUILT_PRODUCTS_DIR/percolator-ui-harness"
fi

plist="$contents/Library/LaunchAgents/$PERCOLATOR_DAEMON_LABEL.plist"
# percolatord runs the menu bar helper from this path, relative to its own directory (Contents/Helpers) since the
# bundle's location isn't known here (#110). The MachService `<label>.person` is the person rendezvous (ADR 0005, #489):
# the app and menu bar helper fetch a ticket there (DaemonIdentity.personServiceName names the same service).
# ProcessType Interactive (#644): unspecified, launchd throttles the daemon's CPU and I/O, so UI requests queued behind
# the builds its agents started. Agents run at default, still below the daemon (#1576).
cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$PERCOLATOR_DAEMON_LABEL</string>
  <key>BundleProgram</key>
  <string>Contents/Helpers/percolatord</string>
  <key>ProgramArguments</key>
  <array>
    <string>percolatord</string>
    <string>--menu-bar</string>
    <string>$PERCOLATOR_MENU_BAR_NAME.app/Contents/MacOS/$PERCOLATOR_MENU_BAR_NAME</string>
    <string>--person-service</string>
    <string>$PERCOLATOR_DAEMON_LABEL.person</string>
  </array>
  <key>MachServices</key>
  <dict>
    <key>$PERCOLATOR_DAEMON_LABEL.person</key>
    <true/>
  </dict>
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
  <key>ProcessType</key>
  <string>Interactive</string>
</dict>
</plist>
PLIST
plutil -lint "$plist"
