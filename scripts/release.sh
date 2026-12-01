#!/usr/bin/env bash
# Build, sign (Developer ID), notarize and staple a Percolator release, make its DMG and Sparkle appcast, and with
# --publish upload them to R2. One-time setup: docs/releasing.md.
#
# Usage:
#   scripts/release.sh                          build the next version (scripts/release-version.sh mac) into
#                                               build/release/<version>/, upload nothing
#   scripts/release.sh --version 26.2           build that version instead
#   scripts/release.sh --publish                also upload, then tag mac/<version> (and offer to push the tag)
# The version needs committed notes (scripts/release-notes/compile.sh mac <version>) and no pending mac fragments;
# the public part is embedded in the appcast. The version must be greater than every one in the live appcast.
#
# Every tool is overridable by env (XCODEBUILD, CODESIGN, XCRUN, DITTO, HDIUTIL, SPCTL, SECURITY, PLISTBUDDY,
# CURL, WRANGLER, GIT, SPARKLE_BIN, DSYMS = scripts/dsyms), as are PERCOLATOR_RELEASE_ROOT, PERCOLATOR_RELEASE_YEAR and PERCOLATOR_NOTARY_PROFILE
# (scripts/tests/test-release.sh runs it against stubs).
set -euo pipefail
export NO_COLOR=1

root=${PERCOLATOR_RELEASE_ROOT:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)}
team=${PERCOLATOR_TEAM:-THP5S299RN}
profile=${PERCOLATOR_NOTARY_PROFILE:-percolator-notary}
bucket=${PERCOLATOR_R2_BUCKET:-percolator-releases}
prefix=${PERCOLATOR_R2_PREFIX-}
download_prefix=${PERCOLATOR_DOWNLOAD_PREFIX:-https://percolator.updates.butitworks.com/}
feed=${PERCOLATOR_FEED_URL:-${download_prefix}appcast.xml}
release_root="$root/build/release"

XCODEBUILD=${XCODEBUILD:-xcodebuild}
CODESIGN=${CODESIGN:-codesign}
XCRUN=${XCRUN:-xcrun}
DITTO=${DITTO:-ditto}
HDIUTIL=${HDIUTIL:-hdiutil}
SPCTL=${SPCTL:-spctl}
SECURITY=${SECURITY:-security}
PLISTBUDDY=${PLISTBUDDY:-/usr/libexec/PlistBuddy}
CURL=${CURL:-curl}
WRANGLER=${WRANGLER:-wrangler}
GIT=${GIT:-git}
SPARKLE_BIN=${SPARKLE_BIN:-$release_root/SourcePackages/artifacts/sparkle/Sparkle/bin}

die() { echo "error: $*" >&2; exit 1; }
step() { echo "==> $*"; }
usage() { sed -n '2,15s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; }

version= publish=0
while (($#)); do
  case "$1" in
    --version) [[ $# -ge 2 ]] || die "--version needs a value"; version=$2; shift ;;
    --publish) publish=1 ;;
    -h | --help) usage; exit 0 ;;
    -*) die "unknown option $1" ;;
    *) die "unexpected argument $1 (the version is --version <v>)" ;;
  esac
  shift
done

# Helpers (version, notes) come from this script's own directory; the tags and notes they read are root's.
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
DSYMS=${DSYMS:-$here/dsyms}
export PERCOLATOR_RELEASE_ROOT=$root GIT
# shellcheck source=release-notes/lib.sh
source "$here/release-notes/lib.sh"

# 1. Preflight
if [[ -z "$version" ]]; then version=$("$here/release-version.sh" mac) || die "can't work out the next version"; fi
[[ "$version" =~ ^[0-9]+\.[0-9]+$ ]] || die "version must be YY.N, got '$version'"
echo "Releasing Percolator $version"
tools=("$XCODEBUILD" "$XCRUN" "$CODESIGN" "$DITTO" "$HDIUTIL" "$SPCTL" "$SECURITY" "$PLISTBUDDY" "$CURL" "$GIT")
((publish)) && tools+=("$WRANGLER")
for tool in "${tools[@]}"; do
  command -v "$tool" > /dev/null || die "$tool not found"
done
tree=$("$GIT" -C "$root" status --porcelain --untracked-files=all)
[[ -z "$tree" ]] || die "the git tree isn't clean; commit or stash first:"$'\n'"$tree"
shipped=$("$GIT" -C "$root" rev-parse HEAD)
tag="mac/$version"
if "$GIT" -C "$root" rev-parse -q --verify "refs/tags/$tag" > /dev/null; then die "the tag $tag already exists"; fi

# Release notes: compiled and committed, and nothing for mac left pending.
notes_file="$notes_dir/mac/$version.md"
[[ -f "$notes_file" ]] ||
  die "no release notes at $notes_file; run scripts/release-notes/compile.sh mac $version and commit it"
pending=
all_platforms=$(platforms | tr '\n' ',' | sed 's/,$//')
shopt -s nullglob
for fragment in "$next_dir"/*.txt; do
  hit=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -n "${line//[[:space:]]/}" ]] || continue
    parse_fragment_line "$line" "${fragment#"$root/"}"
    if list_has "${frag_plist:-$all_platforms}" mac; then hit=1; fi # (no break: every line is validated)
  done < "$fragment"
  ((hit == 0)) || pending+="  ${fragment#"$root/"}"$'\n'
done
shopt -u nullglob
[[ -z "$pending" ]] ||
  die "pending release notes for mac; run scripts/release-notes/compile.sh mac $version and commit:"$'\n'"$pending"
public_notes=$("$here/release-notes/read.sh" mac "$version") || die "can't read the release notes for mac $version"
# The app target's xcconfig (ADR 0011). Exactly one unconditional `PERCOLATOR_SU_PUBLIC_KEY = <key>` line: Xcode lets a
# [config=] line or a later assignment win, so another one would make this check a key Release doesn't embed. As Xcode
# reads it: `//` starts a comment, `$()` is empty (base64 `//` is written `/$()/`).
key_config="$root/apps/mac/Config/Percolator.xcconfig"
key_lines=$(grep -c '^[[:space:]]*PERCOLATOR_SU_PUBLIC_KEY[^A-Za-z0-9_]' "$key_config" || true)
key_line=$(grep '^[[:space:]]*PERCOLATOR_SU_PUBLIC_KEY[[:space:]]*=' "$key_config" || true)
[[ "$key_lines" == 1 && -n "$key_line" ]] ||
  die "apps/mac/Config/Percolator.xcconfig needs exactly one PERCOLATOR_SU_PUBLIC_KEY line, unconditional (found $key_lines)"
public_key=${key_line#*=}
public_key=${public_key%%//*}
public_key=${public_key//\$()/}
public_key=$(echo "$public_key" | tr -d "\"' \t\r")
[[ -n "$public_key" ]] || die "PERCOLATOR_SU_PUBLIC_KEY is empty in apps/mac/Config/Percolator.xcconfig (run Sparkle's generate_keys)"
# The DMG is signed by the identity's SHA-1 hash: a renewed certificate keeps the same name.
identities=$("$SECURITY" find-identity -v -p codesigning)
identity_line=$(grep -m1 -e "\"Developer ID Application: .* ($team)\"" <<< "$identities" || true)
identity=$(sed -n 's/.*"\(Developer ID Application: .*\)".*/\1/p' <<< "$identity_line")
identity_hash=$(sed -n 's/^[[:space:]]*[0-9]*)[[:space:]]*\([0-9A-Fa-f]\{40\}\)[[:space:]].*/\1/p' <<< "$identity_line")
[[ -n "$identity" && -n "$identity_hash" ]] || die "no 'Developer ID Application: … ($team)' identity in the keychain"
"$XCRUN" notarytool history --keychain-profile "$profile" > /dev/null ||
  die "notarytool can't use the keychain profile '$profile' (xcrun notarytool store-credentials $profile)"

# The build number is the commit count (monotonic on main).
build=$("$GIT" -C "$root" rev-list --count HEAD)

# The live appcast, fetched now so a version or build that can't ship is refused before any build or notarization
fetched=$(mktemp -d)
trap 'rm -rf "$fetched"' EXIT
live_appcast="$fetched/appcast.xml"
code=0
http=$("$CURL" -fsS -o "$live_appcast" -w '%{http_code}' "$feed") || code=$?
if [[ "$http" == 404 ]]; then
  echo "no live appcast at $feed: first release"
  rm -f "$live_appcast"
elif ((code != 0)); then
  die "fetching $feed failed (curl $code, HTTP $http)"
else
  # Both spellings: the <sparkle:version> element and the older enclosure attribute.
  published() { # published <name>: every value of sparkle:<name> in the live appcast
    grep -o -e "<sparkle:$1>[^<]*</sparkle:$1>" -e "sparkle:$1=\"[^\"]*\"" "$live_appcast" |
      sed -e "s/^<sparkle:$1>//" -e "s/<\/sparkle:$1>$//" -e "s/^sparkle:$1=\"//" -e 's/"$//' || true
  }
  version_gt() { # version_gt <a> <b>: a > b, comparing dotted numbers component by component
    local -a x y
    local i n a b
    IFS=. read -r -a x <<< "$1"; IFS=. read -r -a y <<< "$2"
    n=${#x[@]}; ((${#y[@]} > n)) && n=${#y[@]}
    for ((i = 0; i < n; i++)); do
      a=$((10#${x[i]:-0})); b=$((10#${y[i]:-0}))
      ((a != b)) && { ((a > b)); return; }
    done
    return 1
  }
  while IFS= read -r existing; do
    [[ "$existing" =~ ^[0-9]+(\.[0-9]+)*$ ]] || continue
    version_gt "$version" "$existing" || die "version $version isn't greater than the live appcast's version $existing"
  done <<< "$(published shortVersionString)"
  while IFS= read -r existing; do
    [[ "$existing" =~ ^[0-9]+$ ]] || continue
    ((build > 10#$existing)) ||
      die "build $build isn't greater than the live appcast's build $existing (release from main, after the last release)"
  done <<< "$(published version)"
fi

# 2. Work dir
work="$release_root/$version"
updates="$work/updates"
rm -rf "$work"
mkdir -p "$updates"
echo "Percolator $version ($build), signed as $identity ($identity_hash)"

# 3. Archive and export
step "Archiving"
"$here/remove-stale-pbxproj.sh" "$root"
"$XCODEBUILD" archive \
  -project "$root/apps/mac/Percolator.xcodeproj" \
  -scheme Percolator \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -archivePath "$work/Percolator.xcarchive" \
  -clonedSourcePackagesDirPath "$release_root/SourcePackages" \
  -skipPackagePluginValidation \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="Developer ID Application" \
  DEVELOPMENT_TEAM="$team" \
  OTHER_CODE_SIGN_FLAGS=--timestamp \
  MARKETING_VERSION="$version" \
  CURRENT_PROJECT_VERSION="$build"

# Sparkle's tools come with the package the archive resolved; the Keychain's EdDSA key must be the xcconfig's, or
# generate_appcast would sign an update no installed copy accepts.
for tool in generate_appcast generate_keys; do
  [[ -x "$SPARKLE_BIN/$tool" ]] || die "no $tool in $SPARKLE_BIN"
done
keychain_key=$("$SPARKLE_BIN/generate_keys" -p) || die "generate_keys -p can't read the EdDSA key from the login Keychain"
keychain_key=$(tr -d " \t\r\n" <<< "$keychain_key")
[[ "$keychain_key" == "$public_key" ]] ||
  die "the Keychain's EdDSA public key is '$keychain_key', but Percolator.xcconfig's PERCOLATOR_SU_PUBLIC_KEY is $public_key"
cat > "$work/ExportOptions.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>developer-id</string>
  <key>signingStyle</key>
  <string>manual</string>
  <key>teamID</key>
  <string>$team</string>
  <key>signingCertificate</key>
  <string>Developer ID Application</string>
</dict>
</plist>
PLIST
step "Exporting"
"$XCODEBUILD" -exportArchive \
  -archivePath "$work/Percolator.xcarchive" \
  -exportPath "$work/export" \
  -exportOptionsPlist "$work/ExportOptions.plist"
app="$work/export/Percolator.app"
[[ -d "$app" ]] || die "the export made no Percolator.app"

# 4. Verify
step "Verifying the signature"
# The menu bar helper (#110) is an app bundle in Helpers: notarization wants it hardened-runtime signed like the rest.
# The browser host (#322) is one too, with its framework and four helper apps (Contents/Frameworks), each signed with
# its own entitlements (scripts/browser-host/sign.sh, install mode): every one must be hardened and free of
# get-task-allow, and the export's re-signing must have kept exactly what each needs (a helper that lost one crashes).
# Every helper app found there is checked, so a new one (an Alerts helper) can't ship unchecked.
browser_host="$app/Contents/Helpers/Percolator Browser Host.app"
browser_helpers="$browser_host/Contents/Frameworks"
helper_app() { echo "$browser_helpers/Percolator Browser Host Helper$1.app"; }
helpers=("$app/Contents/Helpers/percolatord" "$app/Contents/Helpers/percolator-pty-helper" "$app/Contents/Helpers/percolator-mcp" "$app/Contents/Helpers/percolator-sim-worker" "$app/Contents/Helpers/xcslot" "$app/Contents/Helpers/Percolator Menu.app" "$browser_host" "$browser_helpers/Chromium Embedded Framework.framework")
for suffix in "" " (GPU)" " (Plugin)" " (Renderer)"; do helpers+=("$(helper_app "$suffix")"); done
if [[ -d "$browser_helpers" ]]; then
  while IFS= read -r -d '' found; do
    known=0
    for helper in "${helpers[@]}"; do [[ "$helper" == "$found" ]] && known=1; done
    ((known)) || helpers+=("$found")
  done < <(find "$browser_helpers" -maxdepth 1 -name '*.app' -print0 | LC_ALL=C sort -z)
fi
# Entitlements each must have (+) and must not have (-), as sign.sh's install mode signs them (entitlements/*.plist).
jit=com.apple.security.cs.allow-jit
unsigned_memory=com.apple.security.cs.allow-unsigned-executable-memory
no_library_validation=com.apple.security.cs.disable-library-validation
required_entitlements() { # required_entitlements <helper>: "+key"/"-key" words
  case "$1" in
    "$browser_host") echo "-$no_library_validation" ;;
    "$(helper_app "")") echo "-$no_library_validation" ;;
    "$(helper_app " (GPU)")") echo "+$unsigned_memory -$no_library_validation" ;;
    "$(helper_app " (Plugin)")") echo "+$jit +$unsigned_memory +$no_library_validation" ;;
    # The sandboxed renderer (#343) runs web content: JIT only, nothing that widens what injected code can map.
    "$(helper_app " (Renderer)")") echo "+$jit -$unsigned_memory -$no_library_validation" ;;
  esac
}
"$CODESIGN" --verify --deep --strict --verbose=2 "$app" || die "codesign --verify failed for Percolator.app"
for helper in "${helpers[@]}"; do
  name=$(basename "$helper")
  [[ -e "$helper" ]] || die "$name is missing from the app"
  "$CODESIGN" --verify --deep --strict --verbose=2 "$helper" || die "codesign --verify failed for $name"
  # Captured first: grep -q in a pipe could end codesign with SIGPIPE, which pipefail reports as a failure.
  details=$("$CODESIGN" -d --verbose=2 "$helper" 2>&1) || die "codesign -d failed for $name"
  grep -q 'flags=0x[0-9a-f]*([^)]*runtime' <<< "$details" || die "$name is not signed with the hardened runtime"
  # No entitlements = empty output, exit 0 (fine: nothing below matches).
  entitlements=$("$CODESIGN" -d --entitlements - --xml "$helper" 2> /dev/null) ||
    die "codesign can't read the entitlements of $name"
  entitlements=$(tr -d ' \t\r\n' <<< "$entitlements") # (not ${…//…}: quadratic on a large string)
  [[ "$entitlements" != *'get-task-allow</key><true/>'* ]] || die "$name has the get-task-allow entitlement"
  for rule in $(required_entitlements "$helper"); do
    key=${rule:1}
    if [[ "$rule" == +* ]]; then
      [[ "$entitlements" == *"<key>$key</key><true/>"* ]] || die "$name lacks the $key entitlement"
    else
      [[ "$entitlements" != *"<key>$key</key><true/>"* ]] || die "$name has the $key entitlement"
    fi
  done
done
# #542: a hardened daemon gives a person ticket only to a peer stating get-task-allow false (apps/mac/Release.entitlements;
# LWCR can't match an absent key): an export that dropped it would lock the person out of the shipped app.
for bundle in "$app" "$app/Contents/Helpers/Percolator Menu.app"; do
  name=$(basename "$bundle")
  entitlements=$("$CODESIGN" -d --entitlements - --xml "$bundle" 2> /dev/null) || die "codesign can't read the entitlements of $name"
  entitlements=$(tr -d ' \t\r\n' <<< "$entitlements")
  [[ "$entitlements" == *'<key>com.apple.security.get-task-allow</key><false/>'* ]] ||
    die "$name doesn't state get-task-allow false"
done
info="$app/Contents/Info.plist"
plist_value() { "$PLISTBUDDY" -c "Print :$1" "$info" 2> /dev/null || true; }
[[ $(plist_value SUFeedURL) == "$feed" ]] || die "SUFeedURL is '$(plist_value SUFeedURL)', expected $feed"
[[ $(plist_value SUPublicEDKey) == "$public_key" ]] ||
  die "SUPublicEDKey is '$(plist_value SUPublicEDKey)', expected Percolator.xcconfig's $public_key"
[[ $(plist_value CFBundleShortVersionString) == "$version" ]] ||
  die "CFBundleShortVersionString is '$(plist_value CFBundleShortVersionString)', expected $version"
[[ $(plist_value CFBundleVersion) == "$build" ]] || die "CFBundleVersion is '$(plist_value CFBundleVersion)', expected $build"

# dSYMs (#720): every binary's, checked by UUID and kept in build/dsyms before notarization; --publish also uploads
# them to the private symbols repo (a failed upload only warns: the next one sends it). docs/releasing.md.
step "Keeping the dSYMs"
dsyms_args=(release "$work/Percolator.xcarchive" "$app" "$build")
((publish)) && dsyms_args+=(--upload)
PERCOLATOR_DSYMS_DIR=${PERCOLATOR_DSYMS_DIR:-$root/build/dsyms} "$DSYMS" "${dsyms_args[@]}" || die "the archive's dSYMs can't be kept (scripts/dsyms)"

# 5. Notarize, staple, DMG
notarize() { # notarize <file>
  local output status=0 id
  output=$("$XCRUN" notarytool submit "$1" --keychain-profile "$profile" --wait 2>&1) || status=$?
  echo "$output"
  if ((status != 0)) || ! grep -q 'status: Accepted' <<< "$output"; then
    id=$(sed -n 's/^[[:space:]]*id: //p' <<< "$output" | head -1)
    die "notarization of $(basename "$1") failed; see xcrun notarytool log ${id:-<id>} --keychain-profile $profile"
  fi
}
step "Notarizing the app"
"$DITTO" -c -k --keepParent "$app" "$work/notarize.zip"
notarize "$work/notarize.zip"
"$XCRUN" stapler staple "$app"
"$XCRUN" stapler validate "$app"
zip="$updates/Percolator-$version.zip"
"$DITTO" -c -k --keepParent "$app" "$zip"

step "Making the DMG"
dmg="$work/Percolator-$version.dmg"
staging="$work/dmg"
mkdir -p "$staging"
"$DITTO" "$app" "$staging/Percolator.app"
ln -s /Applications "$staging/Applications"
"$HDIUTIL" create -volname Percolator -srcfolder "$staging" -ov -format UDZO "$dmg"
"$CODESIGN" --force --sign "$identity_hash" --timestamp "$dmg"
notarize "$dmg"
"$XCRUN" stapler staple "$dmg"
"$XCRUN" stapler validate "$dmg"

step "Checking Gatekeeper"
"$SPCTL" -a -t exec -vv "$app" || die "Gatekeeper rejects the app"
"$SPCTL" -a -t open --context context:primary-signature -vv "$dmg" || die "Gatekeeper rejects the DMG"

# 6. Appcast; only the zip goes beside it, so the version has one archive
step "Updating the appcast"
if [[ -f "$live_appcast" ]]; then cp "$live_appcast" "$updates/appcast.xml"; fi
appcast_args=(--download-url-prefix "$download_prefix")
if [[ -n "$public_notes" ]]; then
  printf '%s\n' "$public_notes" > "$updates/Percolator-$version.md"
  appcast_args+=(--embed-release-notes)
fi
"$SPARKLE_BIN/generate_appcast" "${appcast_args[@]}" "$updates"

# 7. Upload; the appcast goes last so it never names an archive that isn't there yet
files=("$zip" "$dmg" "$dmg" "$updates/appcast.xml")
names=("Percolator-$version.zip" "Percolator-$version.dmg" Percolator.dmg appcast.xml)
if ((!publish)); then
  echo
  echo "Built Percolator $version ($build) in $work. With --publish this uploads:"
  for i in "${!files[@]}"; do echo "  $bucket/$prefix${names[i]}  <-  ${files[i]}"; done
  exit 0
fi
step "Uploading"
for i in "${!files[@]}"; do
  extra=()
  # The appcast and the stable Percolator.dmg change with every release; versioned archives never do.
  case "${names[i]}" in
    appcast.xml) extra=(--cache-control no-cache --content-type application/xml) ;;
    Percolator.dmg) extra=(--cache-control no-cache) ;;
  esac
  "$WRANGLER" r2 object put "$bucket/$prefix${names[i]}" --file "${files[i]}" --remote ${extra[@]+"${extra[@]}"}
done
echo
echo "Published Percolator $version ($build):"
echo "  appcast   $feed"
echo "  download  ${download_prefix}Percolator.dmg"

# 8. Tag the shipped commit, only now that it is out
"$GIT" -C "$root" tag -a "$tag" "$shipped" -m "Percolator $version" || die "published, but couldn't create the tag; run: git tag -a $tag $shipped -m 'Percolator $version'"
echo "  tag       $tag -> $shipped"
answer=n
if [[ -t 0 ]]; then
  read -r -p "Push tag $tag to origin? [y/N] " answer || answer=n
fi
if [[ "$answer" == [yY]* ]]; then
  "$GIT" -C "$root" push origin "$tag" || { echo "error: pushing $tag failed; run: git push origin $tag" >&2; exit 1; }
else
  echo "Push the tag with: git push origin $tag"
fi
