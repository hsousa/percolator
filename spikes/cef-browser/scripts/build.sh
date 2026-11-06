#!/usr/bin/env bash
# Builds the CEF spike into spikes/cef-browser/out:
#   PercolatorCEFHost.app  CEF host (windowed Alloy browser in an invisible
#                          window) + its four helper apps
#   CEFViewer.app          Swift viewer showing the browser via CALayerHost
# Raw clang++/swiftc, no Xcode project. CEF's own CMake builds only the
# wrapper library (scripts/fetch-cef.sh).
#   build.sh          both
#   build.sh viewer   the viewer only
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
out="$here/out"
mkdir -p "$out/obj"

min=27.0

build_viewer() {
  local app="$out/CEFViewer.app"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS"
  swiftc -O -swift-version 5 -target arm64-apple-macos$min \
    -o "$app/Contents/MacOS/CEFViewer" "$here"/viewer/*.swift
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>CEFViewer</string>
  <key>CFBundleIdentifier</key><string>dev.percolator.cef-spike.viewer</string>
  <key>CFBundleName</key><string>CEF Viewer</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>$min</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
  codesign -s - --force "$app" >/dev/null
  echo "built: $app"
}

if [ "${1:-}" = viewer ]; then
  build_viewer
  exit 0
fi

cef="$("$here/scripts/fetch-cef.sh")"
cxx=(clang++ -std=c++20 -O2 -fobjc-arc -fno-exceptions -fno-rtti -fobjc-call-cxx-cdtors
     -fvisibility-inlines-hidden -Wno-narrowing -mmacosx-version-min=$min -DNDEBUG -I"$cef")
wrapper="$cef/build/libcef_dll_wrapper/libcef_dll_wrapper.a"

plist() { # name exec id [LSUIElement or LSBackgroundOnly]
  cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>$2</string>
  <key>CFBundleIdentifier</key><string>$3</string>
  <key>CFBundleName</key><string>$1</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>${4:-LSUIElement}</key><true/>
  <key>LSMinimumSystemVersion</key><string>$min</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>LSEnvironment</key><dict><key>MallocNanoZone</key><string>0</string></dict>
</dict></plist>
PLIST
}

# --- PercolatorCEFHost.app ---
name=PercolatorCEFHost
id=dev.percolator.cef-spike.host
app="$out/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks"
# Exceptions on for the host's ObjC++: its socket handler catches ObjC
# exceptions, which may unwind through the DevTools/screencast code.
for f in host cdp screencast; do
  "${cxx[@]}" -fexceptions -fobjc-exceptions -x objective-c++ -c "$here/host/$f.mm" -o "$out/obj/$f.o"
done
clang -fobjc-arc -O2 -mmacosx-version-min=$min -DNDEBUG -x objective-c -c "$here/host/encoder.m" -o "$out/obj/encoder.o"
"${cxx[@]}" -c "$here/host/helper.cc" -o "$out/obj/helper.o"
clang++ -mmacosx-version-min=$min -o "$app/Contents/MacOS/$name" \
  "$out/obj/host.o" "$out/obj/cdp.o" "$out/obj/screencast.o" "$out/obj/encoder.o" "$wrapper" \
  -framework AppKit -framework QuartzCore -framework CoreGraphics -framework CoreVideo -framework CoreMedia \
  -framework VideoToolbox -framework ImageIO -Wl,-ObjC
# Background only: never activated, never frontmost (see host.mm main).
plist "$name" "$name" "$id" LSBackgroundOnly > "$app/Contents/Info.plist"
# APFS clone: the framework copy costs no disk.
cp -cR "$cef/Release/Chromium Embedded Framework.framework" "$app/Contents/Frameworks/"
# No "(Alerts)" helper: it only posts notifications and triggers a
# notification permission prompt. CEF runs without it.
for s in "" " (GPU)" " (Plugin)" " (Renderer)"; do
  hname="$name Helper$s"
  h="$app/Contents/Frameworks/$hname.app"
  mkdir -p "$h/Contents/MacOS"
  clang++ -mmacosx-version-min=$min -o "$h/Contents/MacOS/$hname" "$out/obj/helper.o" "$wrapper" -framework AppKit
  suffix="$(echo "$s" | tr -d ' ()' | tr '[:upper:]' '[:lower:]')"
  plist "$hname" "$hname" "$id.helper${suffix:+.$suffix}" > "$h/Contents/Info.plist"
done
# Ad hoc, hardened runtime, inside out (scripts/sign.sh devid for Developer ID).
"$here/scripts/sign.sh" adhoc >/dev/null
echo "built: $app"

build_viewer
