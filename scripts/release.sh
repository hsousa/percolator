#!/usr/bin/env bash
# Build, sign (Developer ID), notarize and staple a Percolator release, make its DMG and Sparkle appcast, and with
# --publish upload them to R2. One-time setup: docs/releasing.md.
#
# Usage:
#   scripts/release.sh 0.2                      build into build/release/0.2/, upload nothing
#   scripts/release.sh 0.2 --notes notes.md     embed release notes (Markdown) in the appcast
#   scripts/release.sh 0.2 --notes notes.md --publish
#
# Every tool is overridable by env (XCODEGEN, XCODEBUILD, CODESIGN, XCRUN, DITTO, HDIUTIL, SPCTL, SECURITY, PLISTBUDDY,
# CURL, WRANGLER, GIT, SPARKLE_BIN), as are PERCOLATOR_RELEASE_ROOT and PERCOLATOR_NOTARY_PROFILE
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

XCODEGEN=${XCODEGEN:-xcodegen}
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
usage() { sed -n '2,13s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; }

version= notes= publish=0
while (($#)); do
  case "$1" in
    --notes) [[ $# -ge 2 ]] || die "--notes needs a file"; notes=$2; shift ;;
    --publish) publish=1 ;;
    -h | --help) usage; exit 0 ;;
    -*) die "unknown option $1" ;;
    *) [[ -z "$version" ]] || die "one version only"; version=$1 ;;
  esac
  shift
done

# 1. Preflight
[[ -n "$version" ]] || { usage >&2; exit 1; }
[[ "$version" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || die "version must be N.N or N.N.N, got '$version'"
[[ -z "$notes" || -f "$notes" ]] || die "no notes file at $notes"
tools=("$XCODEGEN" "$XCODEBUILD" "$XCRUN" "$CODESIGN" "$DITTO" "$HDIUTIL" "$SPCTL" "$SECURITY" "$PLISTBUDDY" "$CURL" "$GIT")
((publish)) && tools+=("$WRANGLER")
for tool in "${tools[@]}"; do
  command -v "$tool" > /dev/null || die "$tool not found"
done
# The tree must be clean, except for the notes file itself when it sits in the repo (untracked or edited).
notes_in_repo=
if [[ -n "$notes" ]]; then
  repo_real=$(cd -- "$root" && pwd -P)
  notes_real="$(cd -- "$(dirname -- "$notes")" && pwd -P)/$(basename -- "$notes")"
  if [[ "$notes_real" == "$repo_real/"* ]]; then notes_in_repo=${notes_real#"$repo_real/"}; fi
fi
tree=$("$GIT" -C "$root" status --porcelain --untracked-files=all)
dirty=
while IFS= read -r entry; do
  [[ -z "$entry" ]] && continue
  [[ -n "$notes_in_repo" && "${entry:3}" == "$notes_in_repo" ]] && continue
  dirty+="$entry"$'\n'
done <<< "$tree"
[[ -z "$dirty" ]] || die "the git tree isn't clean; commit or stash first:"$'\n'"$dirty"
public_key=$(sed -n 's/^[[:space:]]*PERCOLATOR_SU_PUBLIC_KEY:[[:space:]]*//p' "$root/apps/mac/project.yml" | head -1)
public_key=${public_key%%[[:space:]]#*}
public_key=$(echo "$public_key" | tr -d "\"' \t\r")
[[ -n "$public_key" ]] || die "PERCOLATOR_SU_PUBLIC_KEY is empty in apps/mac/project.yml (run Sparkle's generate_keys)"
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
  while IFS= read -r existing; do
    if [[ "$existing" == "$version" ]]; then die "version $version is already in the live appcast"; fi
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
(cd "$root/apps/mac" && "$XCODEGEN" generate --spec project.yml --quiet)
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

# Sparkle's tools come with the package the archive resolved; the Keychain's EdDSA key must be project.yml's, or
# generate_appcast would sign an update no installed copy accepts.
for tool in generate_appcast generate_keys; do
  [[ -x "$SPARKLE_BIN/$tool" ]] || die "no $tool in $SPARKLE_BIN"
done
keychain_key=$("$SPARKLE_BIN/generate_keys" -p) || die "generate_keys -p can't read the EdDSA key from the login Keychain"
keychain_key=$(tr -d " \t\r\n" <<< "$keychain_key")
[[ "$keychain_key" == "$public_key" ]] ||
  die "the Keychain's EdDSA public key is '$keychain_key', but project.yml's PERCOLATOR_SU_PUBLIC_KEY is $public_key"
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
helpers=("$app/Contents/Helpers/percolatord" "$app/Contents/Helpers/percolator-pty-helper" "$app/Contents/Helpers/Percolator Menu.app")
"$CODESIGN" --verify --deep --strict --verbose=2 "$app" || die "codesign --verify failed for Percolator.app"
for helper in "${helpers[@]}"; do
  name=$(basename "$helper")
  [[ -e "$helper" ]] || die "$name is missing from the app"
  "$CODESIGN" --verify --deep --strict --verbose=2 "$helper" || die "codesign --verify failed for $name"
  # Captured first: grep -q in a pipe could end codesign with SIGPIPE, which pipefail reports as a failure.
  details=$("$CODESIGN" -d --verbose=2 "$helper" 2>&1) || die "codesign -d failed for $name"
  grep -q 'flags=0x[0-9a-f]*([^)]*runtime' <<< "$details" || die "$name is not signed with the hardened runtime"
  entitlements=$("$CODESIGN" -d --entitlements - --xml "$helper" 2> /dev/null) ||
    die "codesign can't read the entitlements of $name"
  entitlements=$(tr -d ' \t\r\n' <<< "$entitlements") # (not ${…//…}: quadratic on a large string)
  [[ "$entitlements" != *'get-task-allow</key><true/>'* ]] || die "$name has the get-task-allow entitlement"
done
info="$app/Contents/Info.plist"
plist_value() { "$PLISTBUDDY" -c "Print :$1" "$info" 2> /dev/null || true; }
[[ $(plist_value SUFeedURL) == "$feed" ]] || die "SUFeedURL is '$(plist_value SUFeedURL)', expected $feed"
[[ $(plist_value SUPublicEDKey) == "$public_key" ]] ||
  die "SUPublicEDKey is '$(plist_value SUPublicEDKey)', expected project.yml's $public_key"
[[ $(plist_value CFBundleShortVersionString) == "$version" ]] ||
  die "CFBundleShortVersionString is '$(plist_value CFBundleShortVersionString)', expected $version"
[[ $(plist_value CFBundleVersion) == "$build" ]] || die "CFBundleVersion is '$(plist_value CFBundleVersion)', expected $build"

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
if [[ -n "$notes" ]]; then
  cp "$notes" "$updates/Percolator-$version.md"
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
