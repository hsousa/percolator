#!/usr/bin/env bash
# Tests for scripts/release.sh against stub xcodebuild, codesign, xcrun, hdiutil, spctl, security, curl,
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
origin="$work/origin.git"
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
    echo xcslot > "$contents/Helpers/xcslot"
    [[ -n "${STUB_NO_MCP:-}" ]] || echo mcp > "$contents/Helpers/percolator-mcp"
    [[ -n "${STUB_NO_SIM_WORKER:-}" ]] || echo simworker > "$contents/Helpers/percolator-sim-worker"
    [[ -n "${STUB_NO_MENUBAR:-}" ]] || { mkdir -p "$contents/Helpers/Percolator Menu.app/Contents/MacOS"; echo menu > "$contents/Helpers/Percolator Menu.app/Contents/MacOS/Percolator Menu"; }
    # The browser host, its framework and helper apps; STUB_NO_BROWSER_HELPER names one of those to leave out,
    # STUB_EXTRA_BROWSER_HELPER adds an "(Alerts)" helper app.
    host="$contents/Helpers/Percolator Browser Host.app"
    if [[ -z "${STUB_NO_BROWSER_HOST:-}" ]]; then
      mkdir -p "$host/Contents/MacOS"; echo host > "$host/Contents/MacOS/Percolator Browser Host"
      framework="Chromium Embedded Framework.framework"
      [[ "${STUB_NO_BROWSER_HELPER:-}" == "$framework" ]] ||
        { mkdir -p "$host/Contents/Frameworks/$framework"; echo cef > "$host/Contents/Frameworks/$framework/Chromium Embedded Framework"; }
      extra=(); [[ -n "${STUB_EXTRA_BROWSER_HELPER:-}" ]] && extra=(" (Alerts)")
      for suffix in "" " (GPU)" " (Plugin)" " (Renderer)" ${extra[@]+"${extra[@]}"}; do
        h="Percolator Browser Host Helper$suffix"
        [[ "${STUB_NO_BROWSER_HELPER:-}" == "$h.app" ]] && continue
        mkdir -p "$host/Contents/Frameworks/$h.app/Contents/MacOS"; echo helper > "$host/Contents/Frameworks/$h.app/Contents/MacOS/$h"
      done
    fi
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
# A STUB_* bundle name matches one bundle: the whole last path component.
matches() { [[ -n "$1" && "$target" == *"/$1" ]]; }
case " $* " in
  *" --verify "*)
    if matches "${STUB_VERIFY_FAIL:-}"; then echo "$target: invalid signature" >&2; exit 1; fi ;;
  *" --entitlements "*)
    # Each browser host helper app's own entitlements, as sign.sh's install mode signs them; none for the rest.
    # STUB_DROP_ENTITLEMENT / STUB_ADD_ENTITLEMENT = "<bundle>:<key>" take one away from / give one to one bundle.
    keys=()
    case "$target" in
      *"/Percolator Browser Host Helper (Renderer).app") keys=(com.apple.security.cs.allow-jit) ;;
      *"/Percolator Browser Host Helper (GPU).app") keys=(com.apple.security.cs.allow-unsigned-executable-memory) ;;
      *"/Percolator Browser Host Helper (Plugin).app")
        keys=(com.apple.security.cs.allow-jit com.apple.security.cs.allow-unsigned-executable-memory
          com.apple.security.cs.disable-library-validation) ;;
    esac
    if [[ -n "${STUB_DROP_ENTITLEMENT:-}" ]] && matches "${STUB_DROP_ENTITLEMENT%%:*}"; then
      kept=()
      for key in ${keys[@]+"${keys[@]}"}; do [[ "$key" == "${STUB_DROP_ENTITLEMENT#*:}" ]] || kept+=("$key"); done
      keys=(${kept[@]+"${kept[@]}"})
    fi
    if [[ -n "${STUB_ADD_ENTITLEMENT:-}" ]] && matches "${STUB_ADD_ENTITLEMENT%%:*}"; then keys+=("${STUB_ADD_ENTITLEMENT#*:}"); fi
    # The app and menu bar helper state get-task-allow false (Release.entitlements, #542) unless STUB_NO_TASK_DENY names it.
    falses=()
    if matches "${STUB_TASK_ALLOW:-}"; then
      keys+=(com.apple.security.get-task-allow)
    elif [[ "$target" == */Percolator.app || "$target" == *"/Percolator Menu.app" ]] && ! matches "${STUB_NO_TASK_DENY:-}"; then
      falses=(com.apple.security.get-task-allow)
    fi
    if ((${#keys[@]} + ${#falses[@]})); then
      echo '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>'
      for key in ${keys[@]+"${keys[@]}"}; do echo "  <key>$key</key>"; echo '  <true/>'; done
      for key in ${falses[@]+"${falses[@]}"}; do echo "  <key>$key</key>"; echo '  <false/>'; done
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

cat > "$bin/dsyms" << 'STUB'
#!/usr/bin/env bash
echo "dsyms $* | kept in $PERCOLATOR_DSYMS_DIR" >> "$STUB_LOG"
[[ -z "${STUB_DSYMS_FAIL:-}" ]] || { echo "error: no dSYM for percolatord" >&2; exit 1; }
STUB

for tool in spctl wrangler; do
  printf '#!/usr/bin/env bash\necho "%s $*" >> "$STUB_LOG"\n' "$tool" > "$bin/$tool"
done
chmod +x "$bin/"* "$sparkle/"*

git_() { git -C "$repo" -c user.name=Test -c user.email=test@example.com -c commit.gpgsign=false "$@"; }

notes_file() { # notes_file <version> [content]: the compiled notes for mac; default has all three sections
  mkdir -p "$repo/release-notes/mac"
  if (($# > 1)); then printf '%s\n' "$2" > "$repo/release-notes/mac/$1.md"; return; fi
  cat > "$repo/release-notes/mac/$1.md" << 'MD'
## NEW
- Browser tabs in sessions (#255)
- Release notes on the update dialog (#264)

## FIXED
- Crash on launch (#12, #13)

## INTERNAL
- Rework the sidebar model (#99)
MD
}
commit_all() { git_ add -A; git_ commit -q -m "$1"; }
fragment() { # fragment <name> <line>: a pending note, committed so the tree stays clean
  mkdir -p "$repo/release-notes/next"; printf '%s\n' "$2" > "$repo/release-notes/next/$1.txt"; commit_all "note $1"
}
untag() { git_ tag -d "mac/$1" > /dev/null 2>&1 || true; git -C "$origin" tag -d "mac/$1" > /dev/null 2>&1 || true; }

make_repo() { # make_repo [value after `PERCOLATOR_SU_PUBLIC_KEY = `] [extra xcconfig line before it]
  rm -rf "$repo" "$origin"; mkdir -p "$repo/apps/mac"
  git init -q "$repo"; git init -q --bare "$origin"
  git_ remote add origin "$origin"
  echo 'build/' > "$repo/.gitignore"
  git_ add .gitignore; git_ commit -q -m one
  echo "# readme" > "$repo/README.md"
  git_ add README.md; git_ commit -q -m two
  mkdir -p "$repo/apps/mac/Config"
  cat > "$repo/apps/mac/Config/Percolator.xcconfig" << XCCONFIG
// The app target's settings.
${2-}
PERCOLATOR_SU_PUBLIC_KEY = ${1-testPublicKey=}
XCCONFIG
  git_ add apps; git_ commit -q -m three
  mkdir -p "$repo/release-notes"; printf 'mac\nios\n' > "$repo/release-notes/platforms"
  for v in 26.1 26.2 26.3 27.1; do notes_file "$v"; done
  notes_file 26.9 "$(printf '## INTERNAL\n- Rework the sidebar model (#99)')"
  commit_all "release notes"
}

run() { # run [env assignments...] -- <release.sh args>; sets $status, the calls in $work/log, the output in $work/out
  local assignments=()
  while [[ "$1" != -- ]]; do assignments+=("$1"); shift; done
  shift
  : > "$work/log"
  env STUB_LOG="$work/log" PERCOLATOR_RELEASE_ROOT="$repo" SPARKLE_BIN="$sparkle" \
    XCODEBUILD="$bin/xcodebuild" CODESIGN="$bin/codesign" XCRUN="$bin/xcrun" \
    HDIUTIL="$bin/hdiutil" SPCTL="$bin/spctl" SECURITY="$bin/security" CURL="$bin/curl" WRANGLER="$bin/wrangler" \
    DSYMS="$bin/dsyms" ${assignments[@]+"${assignments[@]}"} "$script" "$@" > "$work/out" 2>&1 < /dev/null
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
known_tags= # tags a test made on purpose
no_tag() { [[ "$(git_ tag --list "mac/*" | tr '\n' " ")" == "$known_tags" ]]; }
no_upload() { ! grep -q '^wrangler' "$work/log"; }
refuses() { # refuses <description> [env...] -- <args>
  local description=$1; shift
  run "$@"
  ((status != 0)) && no_archive && no_upload && no_tag; check "refuses $description before building" $?
}
stops() { # stops <description> <expected error pattern> [env...] : a --publish run that fails, saying why, before any upload
  local description=$1 reason=$2; shift 2
  run "$@" -- --version 26.2 --publish
  ((status != 0)) && no_upload && no_tag && grep -q -e "$reason" "$work/out"; check "$description stops before any upload or tag" $?
}

make_repo
build=$(git -C "$repo" rev-list --count HEAD)
dist="$repo/build/release/26.2"
public() { PERCOLATOR_RELEASE_ROOT="$repo" "$here/../release-notes/read.sh" mac "$1"; }

run -- --version 26.2
check "a dry run exits 0" $((status == 0 ? 0 : 1))
in_order '^xcodebuild archive' '^xcodebuild -exportArchive' '^codesign --verify' '^xcrun notarytool submit' \
  '^xcrun stapler staple' '^hdiutil create' '^generate_appcast'
check "archive, export, verify, notarize, staple, dmg, appcast run in order" $?
no_upload; check "a dry run uploads nothing" $?
grep -q 'Percolator-26.2.zip' "$work/out"; check "a dry run names what it would upload" $?
grep -q "^xcodebuild archive.* CURRENT_PROJECT_VERSION=$build\( \|$\)" "$work/log"
check "the build number is the commit count ($build)" $?
grep -q '^xcodebuild archive.* MARKETING_VERSION=26.2\( \|$\)' "$work/log"; check "the version is MARKETING_VERSION" $?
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
grep -q '^generate_appcast.*| files: Percolator-26.2.md Percolator-26.2.zip appcast.xml | existing=yes' "$work/log"
check "only the zip, its notes and the live appcast are in the appcast folder" $?
grep -q '^generate_appcast.*--embed-release-notes' "$work/log"; check "public notes are embedded" $?
[[ -f "$dist/Percolator-26.2.dmg" && -f "$dist/updates/Percolator-26.2.zip" && -f "$dist/updates/appcast.xml" ]]
check "the dmg, zip and appcast are in build/release/<version>" $?
# Captured first: grep -q in a pipe can end unzip with SIGPIPE, which pipefail reports as a failure.
listing=$(unzip -l "$dist/updates/Percolator-26.2.zip")
grep -q 'Percolator.app/Contents/Info.plist' <<< "$listing"
check "the zip holds Percolator.app" $?
grep -q "^dsyms release $dist/Percolator.xcarchive $dist/export/Percolator.app $build | kept in $repo/build/dsyms\$" "$work/log"
check "a dry run keeps the archive's dSYMs in the root's build/dsyms without uploading them" $?
in_order '^xcodebuild -exportArchive' '^dsyms release' '^xcrun notarytool submit'
check "the dSYMs are kept after the export, before notarization" $?

run -- --version 26.2 --publish
check "a publish run exits 0" $((status == 0 ? 0 : 1))
in_order '^wrangler r2 object put percolator-releases/Percolator-26.2.zip ' \
  '^wrangler r2 object put percolator-releases/Percolator-26.2.dmg ' \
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
! grep -q '^wrangler r2 object put percolator-releases/Percolator-26.2.* --cache-control' "$work/log"
check "the versioned archives keep the default caching" $?
grep -q "^wrangler r2 object put percolator-releases/Percolator-26.2.zip --file $dist/updates/Percolator-26.2.zip" "$work/log"
check "the zip upload names its file" $?
grep -q "^dsyms release $dist/Percolator.xcarchive $dist/export/Percolator.app $build --upload | " "$work/log"
check "a publish run uploads the dSYMs" $?
cmp -s <(public 26.2) "$dist/updates/Percolator-26.2.md"; check "the appcast notes are the public text" $?
! grep -q -e INTERNAL -e 'sidebar' -e '(#' "$dist/updates/Percolator-26.2.md"; check "no INTERNAL section or issue refs in the appcast notes" $?
grep -q -e '^## NEW' -e 'Browser tabs' "$dist/updates/Percolator-26.2.md"; check "the appcast notes hold the NEW section" $?
grep -q '^generate_appcast.*--embed-release-notes' "$work/log"; check "the notes are embedded in the appcast" $?
[[ $(git_ cat-file -t mac/26.2) == tag ]]; check "--publish makes an annotated tag mac/26.2" $?
[[ $(git_ rev-parse "mac/26.2^{commit}") == $(git_ rev-parse HEAD) ]]; check "the tag is on the shipped commit" $?
[[ $(git_ tag -l --format='%(contents:subject)' mac/26.2) == "Percolator 26.2" ]]; check "the tag message names the release" $?
! git -C "$origin" tag --list | grep -q .; check "without a terminal nothing is pushed" $?
grep -q 'git push origin mac/26.2' "$work/out"; check "without a terminal the push command is printed" $?
grep -q 'Releasing Percolator 26.2' "$work/out"; check "the version is announced" $?
run -- --version 26.2 --publish
((status != 0)) && no_archive && no_upload; check "an existing tag mac/26.2 is refused before building" $?
grep -q 'tag mac/26.2 already exists' "$work/out"; check "the existing-tag refusal says why" $?
untag 26.2
run -- --version 26.2
((status == 0)) && no_tag; check "a dry run creates no tag" $?
! grep -q -e 'Push tag' -e 'git push' "$work/out"; check "a dry run doesn't offer to push" $?

# Tag push with a terminal (script gives release.sh a pty); skipped where script isn't available
cat > "$work/tty-run" << SH
#!/usr/bin/env bash
export STUB_LOG="$work/log" PERCOLATOR_RELEASE_ROOT="$repo" SPARKLE_BIN="$sparkle" \\
  XCODEBUILD="$bin/xcodebuild" CODESIGN="$bin/codesign" XCRUN="$bin/xcrun" HDIUTIL="$bin/hdiutil" SPCTL="$bin/spctl" \\
  SECURITY="$bin/security" CURL="$bin/curl" WRANGLER="$bin/wrangler" DSYMS="$bin/dsyms"
exec "$script" --version 26.2 --publish
SH
chmod +x "$work/tty-run"
tty_run() { # tty_run <answer>: a --publish run whose stdin is a terminal answering the push question
  : > "$work/log"; : > "$work/out"
  # The answer is typed once the question is on screen (earlier, the pty would discard it).
  { for ((i = 0; i < 150; i++)); do grep -q 'Push tag' "$work/out" 2> /dev/null && break; sleep 0.2; done
    printf '%s\n' "$1"; sleep 1; } | script -q /dev/null "$work/tty-run" > "$work/out" 2>&1
  status=$?
}
if command -v script > /dev/null && printf 'y\n' | script -q /dev/null bash -c '[[ -t 0 ]]' > /dev/null 2>&1; then
  tty_run y
  ((status == 0)) && git -C "$origin" tag --list | grep -q '^mac/26.2$'; check "answering y pushes the tag to origin" $?
  grep -q 'Push tag mac/26.2 to origin' "$work/out"; check "the push question names the tag" $?
  untag 26.2
  tty_run n
  ((status == 0)) && [[ -n "$(git_ tag --list mac/26.2)" ]] && ! git -C "$origin" tag --list | grep -q .; check "answering n keeps the tag local" $?
  grep -q 'git push origin mac/26.2' "$work/out"; check "answering n prints the push command" $?
  untag 26.2
  tty_run ""
  ((status == 0)) && ! git -C "$origin" tag --list | grep -q .; check "an empty answer doesn't push" $?
  untag 26.2
  git_ remote set-url origin "$work/nowhere.git"
  tty_run y
  ((status != 0)) && grep -q 'pushing mac/26.2 failed' "$work/out" && grep -q 'git push origin mac/26.2' "$work/out" &&
    [[ -n "$(git_ tag --list mac/26.2)" ]]
  check "a failing push exits nonzero, names the command and keeps the tag" $?
  git_ remote set-url origin "$origin"
  untag 26.2
else
  echo "skip tty push tests: no pty from script(1)"
fi

run STUB_CURL=404 -- --version 26.2
((status == 0)) && grep -q '^generate_appcast.*| files: Percolator-26.2.md Percolator-26.2.zip | existing=no' "$work/log"
check "a missing live appcast is a first release" $?
stops "a failed appcast fetch" "fetching .* failed" STUB_CURL=fail
run PERCOLATOR_NOTARY_PROFILE=other-profile -- --version 26.2
grep -q '^xcrun notarytool history --keychain-profile other-profile' "$work/log" &&
  grep -q '^xcrun notarytool submit .*--keychain-profile other-profile' "$work/log"
check "PERCOLATOR_NOTARY_PROFILE picks the profile" $?

refuses "the version 1" -- --version 1
refuses "the version v1.2" -- --version v1.2
refuses "the version 1.2.x" -- --version 1.2.x
refuses "the version 1.2.3.4" -- --version 1.2.3.4
refuses "a three-part version (format)" -- --version 26.2.0
grep -q "YY.N" "$work/out"; check "the three-part refusal says the format" $?
refuses "a positional version" -- 26.2
grep -q -e 'unexpected argument' "$work/out"; check "the positional-version refusal says why" $?
refuses "--version without a value" -- --version
refuses "the removed --notes option" -- --version 26.2 --notes "$work/notes.md"
grep -q 'unknown option --notes' "$work/out"; check "--notes is an unknown option" $?

# Version defaults to the next one from the mac tags
run PERCOLATOR_RELEASE_YEAR=26 --
((status == 0)) && grep -q 'Releasing Percolator 26.1' "$work/out" && grep -q 'MARKETING_VERSION=26.1\( \|$\)' "$work/log"
check "with no tags the version is YY.1" $?
git_ tag mac/26.1
run PERCOLATOR_RELEASE_YEAR=26 --
((status == 0)) && grep -q 'Releasing Percolator 26.2' "$work/out" && grep -q 'MARKETING_VERSION=26.2\( \|$\)' "$work/log"
check "with mac/26.1 tagged the version is 26.2" $?
git_ tag ios/26.5
run PERCOLATOR_RELEASE_YEAR=26 --
((status == 0)) && grep -q 'Releasing Percolator 26.2' "$work/out"; check "an ios tag doesn't count" $?
run PERCOLATOR_RELEASE_YEAR=27 --
((status == 0)) && grep -q 'Releasing Percolator 27.1' "$work/out"; check "a new year starts at YY.1" $?
run PERCOLATOR_RELEASE_YEAR=26 -- --version 26.3
((status == 0)) && grep -q 'Releasing Percolator 26.3' "$work/out" && grep -q 'MARKETING_VERSION=26.3\( \|$\)' "$work/log"
check "--version overrides the computed one" $?
git_ tag mac/26.3; known_tags="mac/26.1 mac/26.3 "
refuses "a computed version (26.4) without notes" PERCOLATOR_RELEASE_YEAR=26 --
grep -q 'release-notes/mac/26.4.md' "$work/out"; check "the computed version's missing notes are named" $?
refuses "a malformed release year" PERCOLATOR_RELEASE_YEAR=2x --
git_ tag -d mac/26.1 mac/26.3 ios/26.5 > /dev/null; known_tags=

# Release notes gate
git_ rm -q release-notes/mac/26.2.md; git_ commit -q -m "drop notes"
refuses "missing compiled notes" -- --version 26.2
grep -q 'release-notes/mac/26.2.md' "$work/out" && grep -q 'compile.sh mac 26.2' "$work/out"; check "the missing-notes refusal names the file and compile.sh" $?
! grep -q '^curl' "$work/log"; check "the notes gate runs before the appcast fetch" $?
notes_file 26.2; commit_all "notes back"
fragment a "NEW: Something pending (#300)"
refuses "a pending fragment with no platform list" -- --version 26.2
grep -q 'release-notes/next/a.txt' "$work/out" && grep -q 'compile' "$work/out"; check "the pending refusal names the fragment" $?
git_ rm -q release-notes/next/a.txt; git_ commit -q -m "drop fragment"
fragment b "FIXED mac: Mac only (#301)"
refuses "a pending fragment for mac" -- --version 26.2
grep -q 'release-notes/next/b.txt' "$work/out"; check "the mac fragment is named" $?
git_ rm -q release-notes/next/b.txt; git_ commit -q -m "drop fragment"
fragment c "NEW ios: iOS only (#302)"
run -- --version 26.2
check "a pending fragment for ios only is allowed" $((status == 0 ? 0 : 1))
fragment d "INTERNAL ios,mac: shared (#303)"
refuses "a pending fragment for ios and mac" -- --version 26.2
git_ rm -q release-notes/next/d.txt; git_ commit -q -m "drop fragment"
printf 'garbage\nNEW ios: x\n' > "$repo/release-notes/next/e.txt"; git_ add -A; git_ commit -q -m "malformed"
refuses "a malformed fragment line" -- --version 26.2
grep -q 'release-notes/next/e.txt' "$work/out" && grep -q 'malformed' "$work/out"; check "the malformed refusal names the file" $?
printf 'new: x\n' > "$repo/release-notes/next/e.txt"; git_ add -A; git_ commit -q -m "lowercase"
refuses "a lowercase type" -- --version 26.2
printf 'Fixed: x\n' > "$repo/release-notes/next/e.txt"; git_ add -A; git_ commit -q -m "Fixed"
refuses "a Fixed: style line" -- --version 26.2
printf 'BOGUS ios: x\n' > "$repo/release-notes/next/e.txt"; git_ add -A; git_ commit -q -m "bogus"
refuses "an unknown type" -- --version 26.2
grep -q "unknown type 'BOGUS'" "$work/out"; check "the unknown type is named" $?
printf 'NEW macos: x\n' > "$repo/release-notes/next/e.txt"; git_ add -A; git_ commit -q -m "bad platform"
refuses "an unknown platform in a fragment" -- --version 26.2
grep -q "unknown platform 'macos'" "$work/out"; check "the unknown platform is named" $?
printf 'NEW ios: x\nNEW ios,mac: y\n' > "$repo/release-notes/next/e.txt"; git_ add -A; git_ commit -q -m "later line mac"
refuses "a mac fragment line after an ios line" -- --version 26.2
printf 'NEW ios: x\r\n' > "$repo/release-notes/next/e.txt"; git_ add -A; git_ commit -q -m "crlf"
run -- --version 26.2
check "a CRLF ios-only fragment is allowed" $((status == 0 ? 0 : 1))
printf 'NEW mac: x\r\n' > "$repo/release-notes/next/e.txt"; git_ add -A; git_ commit -q -m "crlf mac"
refuses "a CRLF mac fragment" -- --version 26.2
git_ rm -q -r release-notes/next; git_ commit -q -m "drop fragments"
run -- --version 26.2
check "an empty next folder is fine" $((status == 0 ? 0 : 1))
rm -rf "$repo/build"

# INTERNAL-only notes have nothing public: no notes file, no --embed-release-notes
run -- --version 26.9
((status == 0)) && ! grep -q -e '--embed-release-notes' "$work/log" && [[ ! -e "$repo/build/release/26.9/updates/Percolator-26.9.md" ]]
check "INTERNAL-only notes embed nothing" $?

# The version must be greater than every one in the live appcast
build=$(git -C "$repo" rev-list --count HEAD) # the commits above moved it
item() { # item <build> <version>: an appcast item as generate_appcast writes it
  echo "<item><sparkle:version>$1</sparkle:version><sparkle:shortVersionString>$2</sparkle:shortVersionString></item>"
}
refuses "a version equal to the live appcast's" STUB_APPCAST="<rss><channel>$(item 1 26.1)$(item 2 26.2)</channel></rss>" -- --version 26.2
grep -q "version 26.2 isn't greater than the live appcast's version 26.2" "$work/out"; check "the equal-version refusal says why" $?
refuses "a version below the live appcast's" STUB_APPCAST="<rss><channel>$(item 1 26.3)</channel></rss>" -- --version 26.2
grep -q "version 26.2 isn't greater than the live appcast's version 26.3" "$work/out"; check "the lower-version refusal says why" $?
refuses "26.1 against the live 26.10 (numeric, not textual)" STUB_APPCAST="<rss><channel>$(item 1 26.10)</channel></rss>" -- --version 26.1
refuses "26.2 against the live 26.2.0 (missing parts are zero)" STUB_APPCAST="<rss><channel>$(item 1 26.2.0)</channel></rss>" -- --version 26.2
refuses "a version below any one of several live versions" STUB_APPCAST="<rss><channel>$(item 1 26.1)$(item 2 27.1)$(item 3 25.9)</channel></rss>" -- --version 26.2
run STUB_APPCAST="<rss><channel>$(item 1 26.1)$(item 2 25.12)</channel></rss>" -- --version 26.2
((status == 0)) && grep -q '^generate_appcast.*| existing=yes' "$work/log"
check "a greater version than every live one goes ahead" $?
run STUB_APPCAST="<rss><channel>$(item 1 26.2.9)</channel></rss>" -- --version 26.3
check "26.3 is greater than the live 26.2.9" $((status == 0 ? 0 : 1))
run STUB_APPCAST="<rss><channel>$(item 1 beta)$(item 2 26.1)</channel></rss>" -- --version 26.2
check "a non-numeric live version is skipped" $((status == 0 ? 0 : 1))
refuses "a version in an enclosure attribute" \
  STUB_APPCAST='<rss><channel><item><enclosure sparkle:version="1" sparkle:shortVersionString="26.2"/></item></channel></rss>' -- --version 26.2
refuses "a build equal to the live appcast's" STUB_APPCAST="<rss><channel>$(item "$build" 26.1)</channel></rss>" -- --version 26.2
grep -q "build $build isn't greater than the live appcast's build $build" "$work/out"
check "the build refusal says why" $?
refuses "a build below the live appcast's" STUB_APPCAST="<rss><channel>$(item 99 26.1)$(item 1 25.1)</channel></rss>" -- --version 26.2
refuses "a build in an enclosure attribute" \
  STUB_APPCAST='<rss><channel><item><enclosure sparkle:version="99" sparkle:shortVersionString="26.1"/></item></channel></rss>' -- --version 26.2
run STUB_CURL=fail -- --version 26.2
((status != 0)) && no_archive; check "a failed appcast fetch stops before the archive" $?
run STUB_NOISY=percolatord -- --version 26.2
check "a helper with long codesign -d output passes" $((status == 0 ? 0 : 1))
stops "a helper with get-task-allow in long entitlements" "get-task-allow entitlement" \
  STUB_TASK_ALLOW=percolatord STUB_NOISY=1
refuses "a missing wrangler with --publish" WRANGLER="$work/nowhere" -- --version 26.2 --publish
run WRANGLER="$work/nowhere" -- --version 26.2
check "a dry run doesn't need wrangler" $((status == 0 ? 0 : 1))
refuses "no Developer ID identity" STUB_IDENTITY=none -- --version 26.2
refuses "a Developer ID identity of another team" STUB_IDENTITY=other -- --version 26.2
refuses "an unusable notary profile" STUB_PROFILE_EXIT=1 -- --version 26.2
echo dirty > "$repo/untracked.txt"
refuses "a dirty tree" -- --version 26.2
grep -q -i 'clean' "$work/out" && grep -q 'untracked.txt' "$work/out"; check "the dirty-tree refusal says why" $?
rm "$repo/untracked.txt"
echo more >> "$repo/release-notes/mac/26.2.md"
refuses "uncommitted edits to the compiled notes" -- --version 26.2
git_ checkout -q -- release-notes
make_repo ''
refuses "an empty public key" -- --version 26.2
grep -q 'PERCOLATOR_SU_PUBLIC_KEY is empty in apps/mac/Config/Percolator.xcconfig' "$work/out"
check "the empty-key refusal names the xcconfig" $?
make_repo '// generate_keys output goes here'
refuses "a public key value that is only a comment" -- --version 26.2
make_repo 'commentedKey= // from generate_keys'
run STUB_KEY=commentedKey= STUB_KEYCHAIN_KEY=commentedKey= -- --version 26.2
check "accepts a public key followed by a comment" $((status == 0 ? 0 : 1))
# Base64 may hold `//`, which starts an xcconfig comment: written `/$()/` (apps/mac/AGENTS.md), read back as `//`.
make_repo 'slash/$()/key='
run STUB_KEY=slash//key= STUB_KEYCHAIN_KEY=slash//key= -- --version 26.2
check "reads a key whose // is written /\$()/" $((status == 0 ? 0 : 1))
# Xcode lets a [config=] line or a later assignment win; the script would check another key than Release embeds.
make_repo 'releaseKey=' 'PERCOLATOR_SU_PUBLIC_KEY[config=Release] = otherKey='
refuses "a [config=] public key line" -- --version 26.2
grep -q 'exactly one PERCOLATOR_SU_PUBLIC_KEY line' "$work/out"; check "the [config=] refusal says why" $?
make_repo 'releaseKey=' 'PERCOLATOR_SU_PUBLIC_KEY = earlierKey='
refuses "two public key lines" -- --version 26.2
make_repo

stops "a codesign --verify failure on the app" "verify failed for Percolator.app" STUB_VERIFY_FAIL=Percolator.app
grep -q -i 'invalid signature' "$work/out"; check "the verify failure is shown" $?
stops "an archive missing a dSYM" "dSYMs can't be kept" STUB_DSYMS_FAIL=1
! grep -q '^xcrun notarytool submit' "$work/log" && grep -q 'no dSYM for percolatord' "$work/out"
check "a missing dSYM stops before notarization, saying which" $?
stops "a codesign --verify failure on a helper" "verify failed for percolatord" STUB_VERIFY_FAIL=percolatord
stops "a helper without the hardened runtime" "hardened runtime" STUB_NO_RUNTIME=percolator-pty-helper
grep -q 'percolator-pty-helper' "$work/out"; check "the runtime refusal names the helper" $?
stops "an MCP server without the hardened runtime" "percolator-mcp is not signed with the hardened runtime" STUB_NO_RUNTIME=percolator-mcp
stops "a missing MCP server" "percolator-mcp is missing from the app" STUB_NO_MCP=1
stops "a sim worker without the hardened runtime" "hardened runtime" STUB_NO_RUNTIME=percolator-sim-worker
grep -q 'percolator-sim-worker is not signed with the hardened runtime' "$work/out"; check "the runtime refusal names the sim worker" $?
stops "a missing sim worker" "percolator-sim-worker is missing from the app" STUB_NO_SIM_WORKER=1
stops "a helper with get-task-allow" "get-task-allow entitlement" STUB_TASK_ALLOW=percolatord
stops "a menu bar helper without the hardened runtime" "Percolator Menu.app is not signed with the hardened runtime" "STUB_NO_RUNTIME=Percolator Menu.app"
stops "a menu bar helper with a bad signature" "verify failed for Percolator Menu.app" "STUB_VERIFY_FAIL=Percolator Menu.app"
stops "a menu bar helper with get-task-allow" "Percolator Menu.app has the get-task-allow entitlement" "STUB_TASK_ALLOW=Percolator Menu.app"
stops "a missing menu bar helper" "Percolator Menu.app is missing from the app" STUB_NO_MENUBAR=1
stops "an app that doesn't state get-task-allow false" "Percolator.app doesn't state get-task-allow false" STUB_NO_TASK_DENY=Percolator.app
stops "a menu bar helper that doesn't state get-task-allow false" "Percolator Menu.app doesn't state get-task-allow false" \
  "STUB_NO_TASK_DENY=Percolator Menu.app"
browser_host_checked() { # the host app, its framework and each helper app: verified, flags read, entitlements read
  local host="/Percolator.app/Contents/Helpers/Percolator Browser Host.app" target
  for target in "$host" "$host/Contents/Frameworks/Chromium Embedded Framework.framework" \
    "$host/Contents/Frameworks/Percolator Browser Host Helper.app" \
    "$host/Contents/Frameworks/Percolator Browser Host Helper (GPU).app" \
    "$host/Contents/Frameworks/Percolator Browser Host Helper (Plugin).app" \
    "$host/Contents/Frameworks/Percolator Browser Host Helper (Renderer).app"; do
    grep -q -e "^codesign --verify --deep --strict --verbose=2 .*$target\$" "$work/log" &&
      grep -q -e "^codesign -d --verbose=2 .*$target\$" "$work/log" &&
      grep -q -e "^codesign -d --entitlements - --xml .*$target\$" "$work/log" || return 1
  done
}
run -- --version 26.2
browser_host_checked; check "the browser host and its four helper apps are verified" $?
stops "a missing browser host" "Percolator Browser Host.app is missing from the app" STUB_NO_BROWSER_HOST=1
stops "a browser host without the hardened runtime" "Percolator Browser Host.app is not signed with the hardened runtime" \
  "STUB_NO_RUNTIME=Percolator Browser Host.app"
stops "a browser host helper app without the hardened runtime" \
  "Percolator Browser Host Helper (GPU).app is not signed with the hardened runtime" \
  "STUB_NO_RUNTIME=Percolator Browser Host Helper (GPU).app"
stops "a browser host helper app with get-task-allow" \
  "Percolator Browser Host Helper (Renderer).app has the get-task-allow entitlement" \
  "STUB_TASK_ALLOW=Percolator Browser Host Helper (Renderer).app"
stops "a browser host helper app with a bad signature" "verify failed for Percolator Browser Host Helper.app" \
  "STUB_VERIFY_FAIL=Percolator Browser Host Helper.app"
stops "a missing browser host helper app" "Percolator Browser Host Helper (Plugin).app is missing from the app" \
  "STUB_NO_BROWSER_HELPER=Percolator Browser Host Helper (Plugin).app"
stops "a missing CEF framework" "Chromium Embedded Framework.framework is missing from the app" \
  "STUB_NO_BROWSER_HELPER=Chromium Embedded Framework.framework"
stops "a CEF framework without the hardened runtime" \
  "Chromium Embedded Framework.framework is not signed with the hardened runtime" \
  "STUB_NO_RUNTIME=Chromium Embedded Framework.framework"
# Each negative names one bundle; the message must name that one (the bundles before it passed).
for bundle in "Percolator Browser Host.app" "Percolator Browser Host Helper.app" "Percolator Browser Host Helper (GPU).app" \
  "Percolator Browser Host Helper (Plugin).app" "Percolator Browser Host Helper (Renderer).app"; do
  stops "$bundle without the hardened runtime" "^error: $bundle is not signed with the hardened runtime" \
    "STUB_NO_RUNTIME=$bundle"
done
jit=com.apple.security.cs.allow-jit
unsigned_memory=com.apple.security.cs.allow-unsigned-executable-memory
no_library_validation=com.apple.security.cs.disable-library-validation
for case in "Percolator Browser Host Helper (Renderer).app:$jit" "Percolator Browser Host Helper (GPU).app:$unsigned_memory" \
  "Percolator Browser Host Helper (Plugin).app:$jit" "Percolator Browser Host Helper (Plugin).app:$unsigned_memory" \
  "Percolator Browser Host Helper (Plugin).app:$no_library_validation"; do
  stops "${case%%:*} without ${case#*:}" "^error: ${case%%:*} lacks the ${case#*:} entitlement" "STUB_DROP_ENTITLEMENT=$case"
done
for bundle in "Percolator Browser Host.app" "Percolator Browser Host Helper.app" "Percolator Browser Host Helper (GPU).app" \
  "Percolator Browser Host Helper (Renderer).app"; do
  stops "$bundle with disable-library-validation" "^error: $bundle has the $no_library_validation entitlement" \
    "STUB_ADD_ENTITLEMENT=$bundle:$no_library_validation"
done
stops "Percolator Browser Host Helper (Renderer).app with allow-unsigned-executable-memory" \
  "^error: Percolator Browser Host Helper (Renderer).app has the $unsigned_memory entitlement" \
  "STUB_ADD_ENTITLEMENT=Percolator Browser Host Helper (Renderer).app:$unsigned_memory"
run STUB_EXTRA_BROWSER_HELPER=1 -- --version 26.2
((status == 0)) && grep -q -e '^codesign -d --verbose=2 .*/Percolator Browser Host Helper (Alerts).app$' "$work/log"
check "an extra browser host helper app found in Frameworks is checked" $?
stops "an extra browser host helper app without the hardened runtime" \
  "^error: Percolator Browser Host Helper (Alerts).app is not signed with the hardened runtime" \
  STUB_EXTRA_BROWSER_HELPER=1 "STUB_NO_RUNTIME=Percolator Browser Host Helper (Alerts).app"
stops "a wrong SUFeedURL" "SUFeedURL is" STUB_FEED=https://example.com/appcast.xml
stops "an empty SUPublicEDKey" "SUPublicEDKey is ''" STUB_KEY=
stops "a SUPublicEDKey other than the xcconfig's" "SUPublicEDKey is 'otherKey='" STUB_KEY=otherKey=
stops "a wrong CFBundleVersion" "CFBundleVersion is '1'" STUB_BUILD=1
stops "a wrong CFBundleShortVersionString" "CFBundleShortVersionString is" STUB_VERSION=9.9
! grep -q '^xcrun notarytool submit' "$work/log"; check "a failed verification never notarizes" $?
stops "a notarization Invalid with exit 0" "notarization of notarize.zip failed" STUB_NOTARY_FAIL=.zip
grep -q 'notarytool log 0f1e2d3c-4b5a' "$work/out"; check "a notarization failure prints the log command" $?
! grep -q '^xcrun stapler staple' "$work/log"; check "a rejected app is not stapled" $?
stops "a notarization failure exit" "notarization of notarize.zip failed" STUB_NOTARY_FAIL=.zip STUB_NOTARY_EXIT=1
stops "a dmg notarization failure" "notarization of Percolator-26.2.dmg failed" STUB_NOTARY_FAIL=.dmg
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
stops "a Keychain EdDSA key other than the xcconfig's" "Keychain's EdDSA public key is 'otherKey='" STUB_KEYCHAIN_KEY=otherKey=
no_export; check "a mismatched Keychain key stops before the export and notarization" $?
stops "a failing generate_keys" "can't read the EdDSA key" STUB_KEYS_FAIL=1
no_export; check "a failing generate_keys stops before the export and notarization" $?

echo
if ((failures)); then echo "$failures failed"; exit 1; fi
echo "all passed"
