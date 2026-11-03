#!/usr/bin/env bash
# Tests for scripts/release.sh against stub xcodegen, xcodebuild, codesign, xcrun, hdiutil, spctl, security, curl,
# wrangler, generate_appcast and generate_keys, in a throwaway git repo (no signing, no notarization, no upload).
# Run: scripts/tests/test-release.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
script="$here/../release.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
bin="$work/bin"
sparkle="$work/sparkle"
repo="$work/repo"
mkdir -p "$bin" "$sparkle"
feed="https://percolator.updates.butitworks.com/appcast.xml"

# Every stub logs "<tool> <args>" to $STUB_LOG. STUB_* variables pick the failure a case needs.
cat > "$bin/xcodebuild" << 'STUB'
#!/usr/bin/env bash
echo "xcodebuild $*" >> "$STUB_LOG"
args=("$@")
option() { local i; for ((i = 0; i < ${#args[@]}; i++)); do [[ "${args[i]}" == "$1" ]] && echo "${args[i + 1]}"; done; }
setting() { local a; for a in "${args[@]}"; do [[ "$a" == "$1="* ]] && echo "${a#*=}"; done; }
case "$1" in
  archive)
    archive=$(option -archivePath); mkdir -p "$archive"
    printf '%s\n%s\n' "$(setting MARKETING_VERSION)" "$(setting CURRENT_PROJECT_VERSION)" > "$archive/versions" ;;
  -exportArchive)
    archive=$(option -archivePath)
    { read -r version; read -r build; } < "$archive/versions"
    contents="$(option -exportPath)/Percolator.app/Contents"
    mkdir -p "$contents/Helpers" "$contents/MacOS"
    echo app > "$contents/MacOS/Percolator"
    echo daemon > "$contents/Helpers/percolatord"
    echo helper > "$contents/Helpers/percolator-pty-helper"
    [[ -n "${STUB_NO_MENUBAR:-}" ]] || { mkdir -p "$contents/Helpers/Percolator Menu.app/Contents/MacOS"; echo menu > "$contents/Helpers/Percolator Menu.app/Contents/MacOS/Percolator Menu"; }
    cat > "$contents/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleShortVersionString</key><string>${STUB_VERSION-$version}</string>
  <key>CFBundleVersion</key><string>${STUB_BUILD-$build}</string>
  <key>SUFeedURL</key><string>${STUB_FEED-https://percolator.updates.butitworks.com/appcast.xml}</string>
  <key>SUPublicEDKey</key><string>${STUB_KEY-testPublicKey=}</string>
</dict>
</plist>
PLIST
    ;;
esac
exit 0
STUB

cat > "$bin/codesign" << 'STUB'
#!/usr/bin/env bash
echo "codesign $*" >> "$STUB_LOG"
target="${*: -1}"
matches() { [[ -n "$1" && "$target" == *"$1" ]]; }
case " $* " in
  *" --verify "*)
    if matches "${STUB_VERIFY_FAIL:-}"; then echo "$target: invalid signature" >&2; exit 1; fi ;;
  *" --entitlements "*)
    if matches "${STUB_TASK_ALLOW:-}"; then
      echo '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>'
      echo '  <key>com.apple.security.get-task-allow</key>'
      echo '  <true/>'
      [[ -n "${STUB_NOISY:-}" ]] && for ((i = 0; i < 5000; i++)); do echo "  <key>com.example.padding.$i</key><false/>"; done
      echo '</dict></plist>'
    fi ;;
  *" -d "*)
    if matches "${STUB_NO_RUNTIME:-}"; then flags='0x0(none)'; else flags='0x10000(runtime)'; fi
    echo "Executable=$target" >&2
    echo "CodeDirectory v=20500 size=1234 flags=$flags hashes=30+7 location=embedded" >&2
    # Output after the flags line: a `codesign -d | grep -q` would end this writer with SIGPIPE.
    [[ -n "${STUB_NOISY:-}" ]] && for ((i = 0; i < 5000; i++)); do echo "Authority=Padding line $i of the signature details" >&2; done ;;
esac
exit 0
STUB

cat > "$bin/xcrun" << 'STUB'
#!/usr/bin/env bash
echo "xcrun $*" >> "$STUB_LOG"
case "$1 $2" in
  "notarytool history") exit "${STUB_PROFILE_EXIT:-0}" ;;
  "notarytool submit")
    echo "Conducting pre-submission checks for $3"
    echo "  id: 0f1e2d3c-4b5a"
    if [[ -n "${STUB_NOTARY_FAIL:-}" && "$3" == *"$STUB_NOTARY_FAIL" ]]; then
      echo "  status: Invalid"; exit "${STUB_NOTARY_EXIT:-0}"
    fi
    echo "  status: Accepted" ;;
esac
exit 0
STUB

cat > "$bin/hdiutil" << 'STUB'
#!/usr/bin/env bash
echo "hdiutil $*" >> "$STUB_LOG"
[[ "$1" == create ]] && echo dmg > "${*: -1}"
exit 0
STUB

cat > "$bin/security" << 'STUB'
#!/usr/bin/env bash
echo "security $*" >> "$STUB_LOG"
echo '  1) 0123456789ABCDEF0123456789ABCDEF01234567 "Apple Development: Someone (OTHERTEAM1)"'
case "${STUB_IDENTITY:-ours}" in
  ours) echo '  2) FEDCBA9876543210FEDCBA9876543210FEDCBA98 "Developer ID Application: Hugo Sousa (THP5S299RN)"'; echo "     2 valid identities found" ;;
  other) echo '  2) FEDCBA9876543210FEDCBA9876543210FEDCBA98 "Developer ID Application: Someone Else (OTHERTEAM1)"'; echo "     2 valid identities found" ;;
  none) echo "     1 valid identities found" ;;
esac
STUB

cat > "$bin/curl" << 'STUB'
#!/usr/bin/env bash
echo "curl $*" >> "$STUB_LOG"
out=
while (($#)); do [[ "$1" == -o ]] && { out=$2; shift; }; shift; done
case "${STUB_CURL:-ok}" in
  ok) echo "${STUB_APPCAST:-<rss><channel><item>0.9</item></channel></rss>}" > "$out"; printf 200 ;;
  404) printf 404; exit 22 ;;
  fail) printf 000; exit 6 ;;
esac
STUB

cat > "$sparkle/generate_appcast" << 'STUB'
#!/usr/bin/env bash
dir="${*: -1}"
existing=no; [[ -f "$dir/appcast.xml" ]] && existing=yes
echo "generate_appcast $* | files: $(ls "$dir" | LC_ALL=C sort | tr '\n' ' ')| existing=$existing" >> "$STUB_LOG"
echo '<rss><channel><item>new</item></channel></rss>' > "$dir/appcast.xml"
STUB

cat > "$sparkle/generate_keys" << 'STUB'
#!/usr/bin/env bash
echo "generate_keys $*" >> "$STUB_LOG"
[[ -n "${STUB_KEYS_FAIL:-}" ]] && { echo "ERROR! There is no existing signing key in the Keychain" >&2; exit 1; }
echo "${STUB_KEYCHAIN_KEY-testPublicKey=}"
STUB

for tool in xcodegen spctl wrangler; do
  printf '#!/usr/bin/env bash\necho "%s $*" >> "$STUB_LOG"\n' "$tool" > "$bin/$tool"
done
chmod +x "$bin/"* "$sparkle/"*

git_() { git -C "$repo" -c user.name=Test -c user.email=test@example.com -c commit.gpgsign=false "$@"; }

make_repo() { # make_repo [public key line value]
  rm -rf "$repo"; mkdir -p "$repo/apps/mac"
  git init -q "$repo"
  echo 'build/' > "$repo/.gitignore"
  git_ add .gitignore; git_ commit -q -m one
  echo "# readme" > "$repo/README.md"
  git_ add README.md; git_ commit -q -m two
  cat > "$repo/apps/mac/project.yml" << YML
targets:
  Percolator:
    settings:
      base:
        PERCOLATOR_SU_PUBLIC_KEY: ${1-testPublicKey=}
YML
  git_ add apps; git_ commit -q -m three
}

run() { # run [env assignments...] -- <release.sh args>; sets $status, the calls in $work/log, the output in $work/out
  local assignments=()
  while [[ "$1" != -- ]]; do assignments+=("$1"); shift; done
  shift
  : > "$work/log"
  env STUB_LOG="$work/log" PERCOLATOR_RELEASE_ROOT="$repo" SPARKLE_BIN="$sparkle" \
    XCODEGEN="$bin/xcodegen" XCODEBUILD="$bin/xcodebuild" CODESIGN="$bin/codesign" XCRUN="$bin/xcrun" \
    HDIUTIL="$bin/hdiutil" SPCTL="$bin/spctl" SECURITY="$bin/security" CURL="$bin/curl" WRANGLER="$bin/wrangler" \
    ${assignments[@]+"${assignments[@]}"} "$script" "$@" > "$work/out" 2>&1
  status=$?
}

check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out"; fi
}
line_of() { grep -n -m1 -e "$1" "$work/log" | cut -d: -f1; }
in_order() { # in_order <pattern>... : each pattern's first call comes after the previous one's
  local previous=0 line
  for pattern in "$@"; do
    line=$(line_of "$pattern"); [[ -n "$line" && "$line" -gt "$previous" ]] || return 1; previous=$line
  done
}
no_archive() { ! grep -q '^xcodebuild archive' "$work/log"; }
no_upload() { ! grep -q '^wrangler' "$work/log"; }
refuses() { # refuses <description> [env...] -- <args>
  local description=$1; shift
  run "$@"
  ((status != 0)) && no_archive && no_upload; check "refuses $description before building" $?
}
stops() { # stops <description> <expected error pattern> [env...] : a --publish run that fails, saying why, before any upload
  local description=$1 reason=$2; shift 2
  run "$@" -- 1.2.0 --publish
  ((status != 0)) && no_upload && grep -q -e "$reason" "$work/out"; check "$description stops before any upload" $?
}

make_repo
build=$(git -C "$repo" rev-list --count HEAD)
dist="$repo/build/release/1.2.0"
echo "## What's new" > "$work/notes.md"

run -- 1.2.0
check "a dry run exits 0" $((status == 0 ? 0 : 1))
in_order '^xcodebuild archive' '^xcodebuild -exportArchive' '^codesign --verify' '^xcrun notarytool submit' \
  '^xcrun stapler staple' '^hdiutil create' '^generate_appcast'
check "archive, export, verify, notarize, staple, dmg, appcast run in order" $?
in_order '^xcodegen generate' '^xcodebuild archive'; check "xcodegen runs before the archive" $?
no_upload; check "a dry run uploads nothing" $?
grep -q 'Percolator-1.2.0.zip' "$work/out"; check "a dry run names what it would upload" $?
grep -q "^xcodebuild archive.* CURRENT_PROJECT_VERSION=$build\( \|$\)" "$work/log"
check "the build number is the commit count ($build)" $?
grep -q '^xcodebuild archive.* MARKETING_VERSION=1.2.0\( \|$\)' "$work/log"; check "the version is MARKETING_VERSION" $?
grep -q '^xcodebuild archive.*-configuration Release' "$work/log" &&
  grep -q '^xcodebuild archive.*CODE_SIGN_STYLE=Manual' "$work/log" &&
  grep -q '^xcodebuild archive.*CODE_SIGN_IDENTITY=Developer ID Application ' "$work/log" &&
  grep -q '^xcodebuild archive.*DEVELOPMENT_TEAM=THP5S299RN' "$work/log" &&
  grep -q '^xcodebuild archive.*OTHER_CODE_SIGN_FLAGS=--timestamp' "$work/log" &&
  grep -q "^xcodebuild archive.*-clonedSourcePackagesDirPath $repo/build/release/SourcePackages" "$work/log"
check "the archive is a Release build signed with Developer ID for the team" $?
grep -q 'developer-id' "$dist/ExportOptions.plist" && grep -q 'THP5S299RN' "$dist/ExportOptions.plist"
check "ExportOptions.plist asks for developer-id with the team" $?
[[ $(grep -c '^codesign --verify --deep --strict' "$work/log") -ge 3 ]]
check "the app and both helpers are verified" $?
grep -q '^xcrun notarytool submit .*--keychain-profile percolator-notary --wait' "$work/log"
check "notarization uses the default profile and waits" $?
grep -q '^xcrun notarytool submit .*\.dmg' "$work/log" && grep -q '^xcrun stapler staple .*\.dmg' "$work/log"
check "the dmg is notarized and stapled" $?
grep -q '^codesign .*--sign FEDCBA9876543210FEDCBA9876543210FEDCBA98 .*--timestamp.*\.dmg' "$work/log"
check "the dmg is signed with the Developer ID identity's hash" $?
grep -q 'signed as Developer ID Application: Hugo Sousa (THP5S299RN)' "$work/out"; check "the identity's name is shown" $?
grep -q '^generate_keys -p' "$work/log" && in_order '^xcodebuild archive' '^generate_keys -p' '^xcodebuild -exportArchive'
check "the Keychain's EdDSA key is read between the archive and the export" $?
in_order '^curl' '^xcodebuild archive'; check "the live appcast is fetched before the archive" $?
grep -q '^spctl -a -t exec' "$work/log" && grep -q '^spctl -a -t open --context context:primary-signature' "$work/log"
check "Gatekeeper assesses the app and the dmg" $?
grep -q '^generate_appcast.*--download-url-prefix https://percolator.updates.butitworks.com/' "$work/log"
check "generate_appcast gets the download prefix" $?
grep -q '^generate_appcast.*| files: Percolator-1.2.0.zip appcast.xml | existing=yes' "$work/log"
check "only the zip (and the live appcast) is in the appcast folder" $?
! grep -q '^generate_appcast.*--embed-release-notes' "$work/log"; check "no notes, no --embed-release-notes" $?
[[ -f "$dist/Percolator-1.2.0.dmg" && -f "$dist/updates/Percolator-1.2.0.zip" && -f "$dist/updates/appcast.xml" ]]
check "the dmg, zip and appcast are in build/release/<version>" $?
unzip -l "$dist/updates/Percolator-1.2.0.zip" | grep -q 'Percolator.app/Contents/Info.plist'
check "the zip holds Percolator.app" $?

run -- 1.2.0 --notes "$work/notes.md" --publish
check "a publish run exits 0" $((status == 0 ? 0 : 1))
in_order '^wrangler r2 object put percolator-releases/Percolator-1.2.0.zip ' \
  '^wrangler r2 object put percolator-releases/Percolator-1.2.0.dmg ' \
  '^wrangler r2 object put percolator-releases/Percolator.dmg ' \
  '^wrangler r2 object put percolator-releases/appcast.xml '
check "uploads zip, dmg, Percolator.dmg, then the appcast" $?
[[ $(grep '^wrangler' "$work/log" | tail -1) == *"/appcast.xml "* ]]; check "the appcast is the last upload" $?
! grep '^wrangler' "$work/log" | grep -q -v -e '--remote'
check "every upload goes to the remote bucket" $?
grep -q '^wrangler r2 object put percolator-releases/appcast.xml .*--cache-control no-cache' "$work/log" &&
  grep -q '^wrangler r2 object put percolator-releases/appcast.xml .*--content-type application/xml' "$work/log"
check "the appcast is uploaded with no-cache as XML" $?
grep -q '^wrangler r2 object put percolator-releases/Percolator.dmg .*--cache-control no-cache' "$work/log"
check "Percolator.dmg is uploaded with no-cache" $?
! grep -q '^wrangler r2 object put percolator-releases/Percolator-1.2.0.* --cache-control' "$work/log"
check "the versioned archives keep the default caching" $?
grep -q "^wrangler r2 object put percolator-releases/Percolator-1.2.0.zip --file $dist/updates/Percolator-1.2.0.zip" "$work/log"
check "the zip upload names its file" $?
cmp -s "$work/notes.md" "$dist/updates/Percolator-1.2.0.md"; check "--notes copies the notes next to the zip" $?
grep -q '^generate_appcast.*--embed-release-notes' "$work/log"; check "--notes embeds the release notes" $?
grep -q '^generate_appcast.*| files: Percolator-1.2.0.md Percolator-1.2.0.zip appcast.xml |' "$work/log"
check "with notes the folder holds the zip and its notes only" $?

run STUB_CURL=404 -- 1.2.0
((status == 0)) && grep -q '^generate_appcast.*| files: Percolator-1.2.0.zip | existing=no' "$work/log"
check "a missing live appcast is a first release" $?
stops "a failed appcast fetch" "fetching .* failed" STUB_CURL=fail
run PERCOLATOR_NOTARY_PROFILE=other-profile -- 1.2.0
grep -q '^xcrun notarytool history --keychain-profile other-profile' "$work/log" &&
  grep -q '^xcrun notarytool submit .*--keychain-profile other-profile' "$work/log"
check "PERCOLATOR_NOTARY_PROFILE picks the profile" $?

refuses "the version 1" -- 1
refuses "the version v1.2" -- v1.2
refuses "the version 1.2.x" -- 1.2.x
refuses "the version 1.2.3.4" -- 1.2.3.4
refuses "no version" --
run -- 1.2
check "accepts a two-part version" $((status == 0 ? 0 : 1))
item() { # item <build> <version>: an appcast item as generate_appcast writes it
  echo "<item><sparkle:version>$1</sparkle:version><sparkle:shortVersionString>$2</sparkle:shortVersionString></item>"
}
refuses "a version already in the live appcast" STUB_APPCAST="<rss><channel>$(item 1 1.1)$(item 2 1.2.0)</channel></rss>" -- 1.2.0
grep -q 'version 1.2.0 is already in the live appcast' "$work/out"; check "the duplicate-version refusal says why" $?
refuses "a build equal to the live appcast's" STUB_APPCAST="<rss><channel>$(item "$build" 1.1)</channel></rss>" -- 1.2.0
grep -q "build $build isn't greater than the live appcast's build $build" "$work/out"
check "the build refusal says why" $?
refuses "a build below the live appcast's" STUB_APPCAST="<rss><channel>$(item 99 1.1)$(item 1 1.0)</channel></rss>" -- 1.2.0
refuses "a version in an enclosure attribute" \
  STUB_APPCAST='<rss><channel><item><enclosure sparkle:version="1" sparkle:shortVersionString="1.2.0"/></item></channel></rss>' -- 1.2.0
refuses "a build in an enclosure attribute" \
  STUB_APPCAST='<rss><channel><item><enclosure sparkle:version="99" sparkle:shortVersionString="1.1"/></item></channel></rss>' -- 1.2.0
run STUB_APPCAST="<rss><channel>$(item 1 1.1)$(item 2 1.2)</channel></rss>" -- 1.2.0
((status == 0)) && grep -q '^generate_appcast.*| existing=yes' "$work/log"
check "a newer version and build than the live appcast's goes ahead" $?
run STUB_CURL=fail -- 1.2.0
((status != 0)) && no_archive; check "a failed appcast fetch stops before the archive" $?
run STUB_NOISY=percolatord -- 1.2.0
check "a helper with long codesign -d output passes" $((status == 0 ? 0 : 1))
stops "a helper with get-task-allow in long entitlements" "get-task-allow entitlement" \
  STUB_TASK_ALLOW=percolatord STUB_NOISY=1
refuses "a missing notes file" -- 1.2.0 --notes "$work/nowhere.md"
refuses "a missing wrangler with --publish" WRANGLER="$work/nowhere" -- 1.2.0 --publish
run WRANGLER="$work/nowhere" -- 1.2.0
check "a dry run doesn't need wrangler" $((status == 0 ? 0 : 1))
refuses "no Developer ID identity" STUB_IDENTITY=none -- 1.2.0
refuses "a Developer ID identity of another team" STUB_IDENTITY=other -- 1.2.0
refuses "an unusable notary profile" STUB_PROFILE_EXIT=1 -- 1.2.0
refuses "a missing xcodegen" XCODEGEN="$work/nowhere" -- 1.2.0
echo dirty > "$repo/untracked.txt"
refuses "a dirty tree" -- 1.2.0
grep -q -i 'clean' "$work/out" && grep -q 'untracked.txt' "$work/out"; check "the dirty-tree refusal says why" $?
cp "$work/notes.md" "$repo/notes.md"
refuses "a dirty tree with the notes file in the repo" -- 1.2.0 --notes "$repo/notes.md"
grep -q '?? untracked.txt' "$work/out" && ! grep -q '?? notes.md' "$work/out"
check "only the other file is named" $?
rm "$repo/untracked.txt"
run -- 1.2.0 --notes "$repo/notes.md"
((status == 0)) && cmp -s "$work/notes.md" "$dist/updates/Percolator-1.2.0.md"
check "an untracked notes file in the repo is allowed" $?
mkdir -p "$repo/release-notes"; mv "$repo/notes.md" "$repo/release-notes/1.2.0.md"
run -- 1.2.0 --notes "$repo/release-notes/1.2.0.md"
check "an untracked notes file in a new folder of the repo is allowed" $((status == 0 ? 0 : 1))
echo other > "$repo/release-notes/other.md"
refuses "another untracked file beside the notes" -- 1.2.0 --notes "$repo/release-notes/1.2.0.md"
rm -rf "$repo/release-notes"
make_repo '""'
refuses "an empty public key" -- 1.2.0
make_repo ''
refuses "a missing public key value" -- 1.2.0
make_repo '"quotedKey="'
run STUB_KEY=quotedKey= STUB_KEYCHAIN_KEY=quotedKey= -- 1.2.0
check "accepts a quoted public key" $((status == 0 ? 0 : 1))
make_repo

stops "a codesign --verify failure on the app" "verify failed for Percolator.app" STUB_VERIFY_FAIL=Percolator.app
grep -q -i 'invalid signature' "$work/out"; check "the verify failure is shown" $?
stops "a codesign --verify failure on a helper" "verify failed for percolatord" STUB_VERIFY_FAIL=percolatord
stops "a helper without the hardened runtime" "hardened runtime" STUB_NO_RUNTIME=percolator-pty-helper
grep -q 'percolator-pty-helper' "$work/out"; check "the runtime refusal names the helper" $?
stops "a helper with get-task-allow" "get-task-allow entitlement" STUB_TASK_ALLOW=percolatord
stops "a menu bar helper without the hardened runtime" "Percolator Menu.app is not signed with the hardened runtime" "STUB_NO_RUNTIME=Percolator Menu.app"
stops "a menu bar helper with a bad signature" "verify failed for Percolator Menu.app" "STUB_VERIFY_FAIL=Percolator Menu.app"
stops "a menu bar helper with get-task-allow" "Percolator Menu.app has the get-task-allow entitlement" "STUB_TASK_ALLOW=Percolator Menu.app"
stops "a missing menu bar helper" "Percolator Menu.app is missing from the app" STUB_NO_MENUBAR=1
stops "a wrong SUFeedURL" "SUFeedURL is" STUB_FEED=https://example.com/appcast.xml
stops "an empty SUPublicEDKey" "SUPublicEDKey is ''" STUB_KEY=
stops "a SUPublicEDKey other than project.yml's" "SUPublicEDKey is 'otherKey='" STUB_KEY=otherKey=
stops "a wrong CFBundleVersion" "CFBundleVersion is '1'" STUB_BUILD=1
stops "a wrong CFBundleShortVersionString" "CFBundleShortVersionString is" STUB_VERSION=9.9
! grep -q '^xcrun notarytool submit' "$work/log"; check "a failed verification never notarizes" $?
stops "a notarization Invalid with exit 0" "notarization of notarize.zip failed" STUB_NOTARY_FAIL=.zip
grep -q 'notarytool log 0f1e2d3c-4b5a' "$work/out"; check "a notarization failure prints the log command" $?
! grep -q '^xcrun stapler staple' "$work/log"; check "a rejected app is not stapled" $?
stops "a notarization failure exit" "notarization of notarize.zip failed" STUB_NOTARY_FAIL=.zip STUB_NOTARY_EXIT=1
stops "a dmg notarization failure" "notarization of Percolator-1.2.0.dmg failed" STUB_NOTARY_FAIL=.dmg
! grep -q '^generate_appcast' "$work/log"; check "a rejected dmg makes no appcast" $?
cat > "$work/spctl-fail" << 'STUB'
#!/usr/bin/env bash
echo "spctl $*" >> "$STUB_LOG"; echo "rejected" >&2; exit 3
STUB
chmod +x "$work/spctl-fail"
stops "a Gatekeeper rejection" "Gatekeeper rejects the app" SPCTL="$work/spctl-fail"
no_export() { ! grep -q '^xcodebuild -exportArchive' "$work/log" && ! grep -q '^xcrun notarytool submit' "$work/log"; }
rm -rf "$sparkle.empty"; mkdir -p "$sparkle.empty"
stops "a missing generate_appcast" "no generate_appcast" SPARKLE_BIN="$sparkle.empty"
no_export; check "a missing generate_appcast stops before the export and notarization" $?
rm -rf "$sparkle.nokeys"; mkdir -p "$sparkle.nokeys"; cp "$sparkle/generate_appcast" "$sparkle.nokeys/"
stops "a missing generate_keys" "no generate_keys" SPARKLE_BIN="$sparkle.nokeys"
no_export; check "a missing generate_keys stops before the export and notarization" $?
stops "a Keychain EdDSA key other than project.yml's" "Keychain's EdDSA public key is 'otherKey='" STUB_KEYCHAIN_KEY=otherKey=
no_export; check "a mismatched Keychain key stops before the export and notarization" $?
stops "a failing generate_keys" "can't read the EdDSA key" STUB_KEYS_FAIL=1
no_export; check "a failing generate_keys stops before the export and notarization" $?

echo
if ((failures)); then echo "$failures failed"; exit 1; fi
echo "all passed"
