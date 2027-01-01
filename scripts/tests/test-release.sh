#!/usr/bin/env bash
# Tests for scripts/release.sh (and its ../github-release.sh) against stub xcodebuild, codesign, xcrun, hdiutil, spctl,
# security, curl, gh (a GitHub store in a folder, answering --jq with the real jq), dsyms, generate_appcast and
# generate_keys, in a throwaway git repo with a bare origin (no signing, no notarization, nothing reaches GitHub).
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
store="$work/github"
mkdir -p "$bin" "$sparkle"
feed="https://percolator.updates.butitworks.com/appcast.xml"
login_keychain="$HOME/Library/Keychains/login.keychain-db"

# Every stub logs "<tool> <args>" to $STUB_LOG. STUB_* variables pick the failure a case needs.
# Every stub logs "<tool> <args>" to $STUB_LOG. STUB_* variables pick the failure a case needs.
cat > "$bin/xcodebuild" << 'STUB'
#!/usr/bin/env bash
echo "xcodebuild $*" >> "$STUB_LOG"
args=("$@")
option() { local i; for ((i = 0; i < ${#args[@]}; i++)); do [[ "${args[i]}" == "$1" ]] && echo "${args[i + 1]}"; done; }
setting() { local a; for a in "${args[@]}"; do [[ "$a" == "$1="* ]] && echo "${a#*=}"; done; }
# iOS (#440): the archive's Info.plist holds the versions; an export to `upload` (ExportOptions destination) sends the
# build to App Store Connect ($STORE/asc/uploaded/<build>). STUB_IOS_UPLOAD_FAIL="<n> <message>": the first n uploads
# fail (Apple refusing a build number it has: "Redundant Binary Upload"). STUB_IOS_EXPORT_FAIL: the local export fails.
if [[ "$1" == archive && "$(option -project)" == */apps/ios/* ]]; then
  archive=$(option -archivePath); mkdir -p "$archive"
  version=$(sed -n 's/^MARKETING_VERSION = //p' "$PERCOLATOR_RELEASE_ROOT/apps/ios/Config/Project.xcconfig")
  cat > "$archive/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>ApplicationProperties</key>
  <dict>
    <key>CFBundleShortVersionString</key><string>${STUB_VERSION-$version}</string>
    <key>CFBundleVersion</key><string>${STUB_BUILD-$(setting CURRENT_PROJECT_VERSION)}</string>
  </dict>
</dict>
</plist>
PLIST
  [[ -z "${STUB_IOS_ARCHIVE_FAIL:-}" ]] || { echo "error: No profiles for 'com.butitworks.percolator.ios'" >&2; exit 65; }
  exit 0
fi
if [[ "$1" == -exportArchive && -f "$(option -archivePath)/Info.plist" ]]; then
  build=$(/usr/libexec/PlistBuddy -c 'Print :ApplicationProperties:CFBundleVersion' "$(option -archivePath)/Info.plist")
  if grep -q '<string>upload</string>' "$(option -exportOptionsPlist)"; then
    if [[ -n "${STUB_IOS_UPLOAD_FAIL:-}" ]]; then
      count=$(cat "$STORE/upload-failures" 2> /dev/null || echo 0)
      if ((count < ${STUB_IOS_UPLOAD_FAIL%% *})); then
        echo $((count + 1)) > "$STORE/upload-failures"; echo "error: ${STUB_IOS_UPLOAD_FAIL#* }" >&2
        [[ "$STUB_IOS_UPLOAD_FAIL" == *Redundant* || "$STUB_IOS_UPLOAD_FAIL" == *"already been used"* ]] && { mkdir -p "$STORE/asc/uploaded"; touch "$STORE/asc/uploaded/$build"; }
        exit 70
      fi
    fi
    mkdir -p "$STORE/asc/uploaded"; touch "$STORE/asc/uploaded/$build"
    # Like Xcode (#1191): an upload records itself in the archive's Info.plist (Distributions), once per upload.
    plist="$(option -archivePath)/Info.plist"
    /usr/libexec/PlistBuddy -c 'Print :Distributions' "$plist" > /dev/null 2>&1 ||
      /usr/libexec/PlistBuddy -c 'Add :Distributions array' "$plist"
    /usr/libexec/PlistBuddy -c "Add :Distributions: string uploaded-$(date +%s%N)" "$plist"
    echo "** EXPORT SUCCEEDED **"
  else
    [[ -z "${STUB_IOS_EXPORT_FAIL:-}" ]] || { echo "error: exportArchive: No signing certificate" >&2; exit 70; }
    mkdir -p "$(option -exportPath)"; echo ipa > "$(option -exportPath)/Percolator.ipa"
  fi
  exit 0
fi
case "$1" in
  -resolvePackageDependencies) # STUB_RESOLVE_SPARKLE: the dir whose tools the resolve brings into SPARKLE_BIN
    [[ -z "${STUB_RESOLVE_SPARKLE:-}" ]] || { mkdir -p "$SPARKLE_BIN"; cp -R "$STUB_RESOLVE_SPARKLE/." "$SPARKLE_BIN/"; } ;;
  archive)
    archive=$(option -archivePath); mkdir -p "$archive"
    # The version comes from the checked-out xcconfig (the release commit writes it), unless passed.
    version=$(setting MARKETING_VERSION)
    [[ -n "$version" ]] || version=$(sed -n 's/^MARKETING_VERSION = //p' "$PERCOLATOR_RELEASE_ROOT/apps/mac/Config/Project.xcconfig")
    printf '%s\n%s\n' "$version" "$(setting CURRENT_PROJECT_VERSION)" > "$archive/versions"
    if [[ -n "${STUB_DURING_ARCHIVE:-}" ]]; then eval "$STUB_DURING_ARCHIVE"; fi ;;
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
    [[ -n "${STUB_NO_PANELS:-}" ]] || echo panels > "$contents/Helpers/percolator-panels"
    [[ -n "${STUB_NO_ISSUE_LINK:-}" ]] || echo issuelink > "$contents/Helpers/percolator-issue-link"
    if [[ -z "${STUB_NO_BROWSER_EXTENSION:-}" ]]; then
      mkdir -p "$contents/Resources/browser-extension"
      echo '{}' > "$contents/Resources/browser-extension/manifest.json"
    fi
    if [[ -z "${STUB_NO_SAFARI:-}" ]]; then
      safari="$contents/PlugIns/PercolatorSafari.appex/Contents"
      mkdir -p "$safari/MacOS" "$safari/Resources"; echo safari > "$safari/MacOS/PercolatorSafari"
      [[ -n "${STUB_NO_SAFARI_SCRIPTS:-}" ]] || echo '{}' > "$safari/Resources/manifest.json"
      printf '<plist version="1.0"><dict><key>PercolatorAppGroup</key><string>%s</string></dict></plist>' \
        "${STUB_SAFARI_GROUP-THP5S299RN.percolator}" > "$safari/Info.plist"
    fi
    if [[ -z "${STUB_NO_BUNDLED_PANELS:-}" ]]; then
      mkdir -p "$contents/Resources/bundled-panels/my-issues"
      echo '{}' > "$contents/Resources/bundled-panels/my-issues/panel.json"
    fi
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
  <key>PercolatorAppGroup</key><string>THP5S299RN.percolator</string>
  <key>SUFeedURL</key><string>${STUB_FEED-https://percolator.updates.butitworks.com/appcast.xml}</string>
  <key>SUPublicEDKey</key><string>${STUB_KEY-testPublicKey=}</string>
  <key>PercolatorBetaFeedURL</key><string>${STUB_BETA_FEED-https://percolator.updates.butitworks.com/beta/appcast.xml}</string>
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
  *" --force "*)
    if matches "${STUB_RESIGN_FAIL:-}"; then echo "$target: errSecInternalComponent" >&2; exit 1; fi
    if [[ -n "${STUB_PROBE_FAIL:-}" && "$target" == */probe ]]; then echo "$target: errSecInternalComponent" >&2; exit 1; fi ;;
  *" --entitlements "*)
    # Each browser host helper app's own entitlements, as sign.sh's install mode signs them; none for the rest.
    # STUB_DROP_ENTITLEMENT / STUB_ADD_ENTITLEMENT = "<bundle>:<key>" take one away from / give one to one bundle.
    keys=()
    case "$target" in
      */PercolatorSafari.appex) keys=(com.apple.security.app-sandbox) ;;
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
      # The app group of the app and its Safari extension (#1710); STUB_NO_GROUP names one signed without.
      if [[ "$target" == */Percolator.app || "$target" == */PercolatorSafari.appex ]] && ! matches "${STUB_NO_GROUP:-}"; then
        echo "  <key>com.apple.security.application-groups</key><array><string>${STUB_SIGNED_GROUP:-THP5S299RN.percolator}</string></array>"
      fi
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
    [[ -z "${STUB_NOTARY_DELAY:-}" ]] || /bin/sleep "$STUB_NOTARY_DELAY" # (the heartbeat case: seconds)
    echo "Conducting pre-submission checks for $3"
    echo "  id: 0f1e2d3c-4b5a"
    if [[ -n "${STUB_NOTARY_FAIL:-}" && "$3" == *"$STUB_NOTARY_FAIL" ]]; then
      echo "  status: Invalid"; exit "${STUB_NOTARY_EXIT:-0}"
    fi
    echo "  status: Accepted" ;;
  "stapler staple") # STUB_STAPLE_FAIL=<n>: the first n tries find no ticket
    [[ $(grep -c '^xcrun stapler staple' "$STUB_LOG") -gt "${STUB_STAPLE_FAIL:-0}" ]] || { echo "Record not found" >&2; exit 65; } ;;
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

# As Sparkle 2's: a delta to the newest zip from each older one, newest first, up to --maximum-deltas; then
# (--maximum-versions 1) the older zips that were no delta source moved to old_updates/ (sources stay).
cat > "$sparkle/generate_appcast" << 'STUB'
#!/usr/bin/env bash
dir="${*: -1}"
existing=no; [[ -f "$dir/appcast.xml" ]] && existing=yes
echo "generate_appcast $* | files: $(ls "$dir" | LC_ALL=C sort | tr '\n' ' ')| existing=$existing" >> "$STUB_LOG"
key=; for ((i = 1; i < $#; i++)); do [[ "${!i}" == --ed-key-file ]] && { j=$((i + 1)); key=${!j}; }; done
[[ -n "$key" && "$(cat "$key" 2> /dev/null)" == testPrivateKey= ]] && echo "appcast-key-read $key" >> "$STUB_LOG"
[[ -n "${STUB_APPCAST_FAIL:-}" ]] && { echo "generate_appcast: error" >&2; exit 1; }
args=("$@") max=5
versions=$(cd "$dir" && ls Percolator-*.zip | sed -e 's/^Percolator-//' -e 's/\.zip$//' | sort -t. -k1,1n -k2,2n -k3,3n)
# (the newest zip's CFBundleShortVersionString: a beta's build says its YY.N)
short=$(tail -1 <<< "$versions"); short=${short%%-beta.*}
echo "<rss><channel><item>new<sparkle:shortVersionString>$short</sparkle:shortVersionString></item></channel></rss>" > "$dir/appcast.xml"
for ((i = 0; i < ${#args[@]}; i++)); do [[ "${args[i]}" == --maximum-deltas ]] && max=${args[i + 1]}; done
versions=$(cd "$dir" && ls Percolator-*.zip | sed -e 's/^Percolator-//' -e 's/\.zip$//' | sort -t. -k1,1n -k2,2n -k3,3n)
newest=$(tail -1 <<< "$versions")
made=0
for v in $(sed '$d' <<< "$versions" | tail -r); do
  if ((made < max)); then
    echo "delta $v -> $newest" > "$dir/Percolator$newest-$v.delta"; made=$((made + 1))
  else
    mkdir -p "$dir/old_updates"; mv "$dir/Percolator-$v.zip" "$dir/old_updates/"
  fi
done
STUB

cat > "$sparkle/generate_keys" << 'STUB'
#!/usr/bin/env bash
echo "generate_keys $*" >> "$STUB_LOG"
[[ -n "${STUB_KEYS_FAIL:-}" ]] && { echo "ERROR! There is no existing signing key in the Keychain" >&2; exit 1; }
if [[ "${1:-}" == -x ]]; then # like the real tool: refuses an existing path; logs its folder's mode
  [[ -n "${STUB_EXPORT_FAIL:-}" ]] && { echo "ERROR! Failed to export" >&2; exit 1; }
  [[ ! -e "$2" ]] || { echo "ERROR: private-key-file already exists: $2" >&2; exit 1; }
  echo "export-dir-mode $(stat -f %Lp "$(dirname "$2")")" >> "$STUB_LOG"
  printf 'testPrivateKey=' > "$2"; exit 0
fi
echo "${STUB_KEYCHAIN_KEY-testPublicKey=}"
STUB

# GitHub: $STORE/rel/<id>/{tag,draft,assets/<name>[,assets/<name>.state]}, $STORE/latest (an id), $STORE/dispatched.
# STUB_CI: green (default: a completed run whose `test` passed, for any commit) | none (no run until a dispatch) |
# broken (listing fails). STUB_CI_DISPATCH: the `test` conclusion of a dispatched run (success). STUB_CI_NIGHTLY: a
# scheduled run 901 for the commit is in progress once CI was dispatched (it cancels 900 by concurrency), green when
# polled. STUB_CI_INFLIGHT=<conclusion>: run 800 for the commit is in progress already (an earlier, killed release
# dispatched it) and ends with that `test` conclusion once polled. STUB_CI_PENDING=<n>: the dispatched run 900 is in progress (test job pending) for its first n polls.
# STUB_CI_VIEW_BROKEN: the wait's poll (`run view --json status,jobs`) fails. STUB_CI_SKIPPED_RUNS: see `run list`.
# STUB_CREATE=after: the create makes the draft but fails. STUB_UPLOAD_FAIL="<n> <message>": the first n uploads fail.
# STUB_UPLOAD_DIE_ON=<name>: that asset's upload leaves a half ("starter") asset and fails for good.
# STUB_DIGEST: the digest listed for every asset. STUB_LIST_LAG=<n>: the n listings after a create miss the new draft.
# STUB_LIST_FAIL: listing the releases fails. STUB_DOWNLOAD_FAIL / STUB_DOWNLOAD_CORRUPT=<name>: that asset's download
# fails / writes other bytes.
cat > "$bin/gh" << 'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$STUB_LOG"
args=("$@")
option() { local i; for ((i = 0; i < ${#args[@]}; i++)); do [[ "${args[i]}" == "$1" ]] && echo "${args[i + 1]}"; done; }
has() { local a; for a in "${args[@]}"; do [[ "$a" == "$1" ]] && return 0; done; return 1; }
release_json() { # release_json <dir>
  local d=$1 assets= sep= f name state digest
  for f in "$d"/assets/*; do
    [[ -f "$f" && "$f" != *.state ]] || continue
    name=$(basename "$f"); state=uploaded
    [[ -f "$f.state" ]] && state=$(cat "$f.state")
    digest=${STUB_DIGEST:-sha256:$(shasum -a 256 "$f" | cut -d' ' -f1)}
    assets+="$sep{\"name\":\"$name\",\"state\":\"$state\",\"digest\":\"$digest\"}"; sep=,
  done
  echo "{\"id\":$(basename "$d"),\"tag_name\":\"$(cat "$d/tag")\",\"draft\":$(cat "$d/draft"),\"prerelease\":$(cat "$d/prerelease" 2> /dev/null || echo false),\"assets\":[$assets]}"
}
find_tag() { local d; for d in "$STORE"/rel/*; do [[ -d "$d" && "$(cat "$d/tag")" == "$1" ]] && { echo "$d"; return; }; done; }
jqf=$(option --jq)
filter() { if [[ -n "$jqf" ]]; then jq -r "$jqf"; else cat; fi; }
case "$1 $2" in
  "api -X")
    id=${4##*/}
    [[ -d "$STORE/rel/$id" ]] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    has draft=false && echo false > "$STORE/rel/$id/draft"
    has make_latest=true && echo "$id" > "$STORE/latest"
    release_json "$STORE/rel/$id" ;;
  "api repos/"*/releases/latest)
    [[ -s "$STORE/latest" ]] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    release_json "$STORE/rel/$(cat "$STORE/latest")" | filter ;;
  "api repos/"*/releases\?*)
    [[ -z "${STUB_LIST_FAIL:-}" ]] || { echo "HTTP 401: Bad credentials" >&2; exit 1; }
    lag=$(cat "$STORE/lag" 2> /dev/null || echo 0)
    if ((lag > 0)); then echo $((lag - 1)) > "$STORE/lag"; echo '[]' | filter; exit 0; fi
    json='[' sep=
    for d in "$STORE"/rel/*; do [[ -d "$d" ]] || continue; json+="$sep$(release_json "$d")"; sep=,; done
    echo "$json]" | filter ;;
  "api repos/"*/releases/*)
    id=${2##*/}
    [[ -d "$STORE/rel/$id" ]] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    release_json "$STORE/rel/$id" | filter ;;
  "release create")
    [[ "${STUB_CREATE:-}" == before ]] && { echo "HTTP 422: Validation Failed" >&2; exit 1; }
    n=$(($(ls "$STORE/rel" 2> /dev/null | wc -l) + 1)); d="$STORE/rel/$n"
    mkdir -p "$d/assets"; echo "$3" > "$d/tag"; has --draft && echo true > "$d/draft" || echo false > "$d/draft"
    has --prerelease && echo true > "$d/prerelease"; echo "$(option --title)" > "$d/title"
    cp "$(option --notes-file)" "$d/notes"
    echo "${STUB_LIST_LAG:-0}" > "$STORE/lag" # GitHub's list shows a new draft only after a while
    [[ "${STUB_CREATE:-}" == after ]] && { echo "HTTP 502: Bad Gateway" >&2; exit 1; }
    echo "https://github.com/x/y/releases/tag/untagged-$n" ;;
  "release upload")
    d=$(find_tag "$3"); [[ -n "$d" ]] || { echo "release not found" >&2; exit 1; }
    name=$(basename "$4")
    if [[ -n "${STUB_UPLOAD_FAIL:-}" ]]; then
      count=$(cat "$STORE/upload-failures" 2> /dev/null || echo 0)
      if ((count < ${STUB_UPLOAD_FAIL%% *})); then echo $((count + 1)) > "$STORE/upload-failures"; echo "${STUB_UPLOAD_FAIL#* }" >&2; exit 1; fi
    fi
    if [[ "${STUB_UPLOAD_DIE_ON:-}" == "$name" ]]; then
      head -c 3 "$4" > "$d/assets/$name"; echo starter > "$d/assets/$name.state"; echo "interrupted" >&2; exit 1
    fi
    rm -f "$d/assets/$name.state"; cp "$4" "$d/assets/$name" ;;
  "release download")
    d=$(find_tag "$3"); [[ -n "$d" ]] || { echo "release not found" >&2; exit 1; }
    name=$(option --pattern)
    [[ "${STUB_DOWNLOAD_FAIL:-}" != "$name" ]] || { echo "HTTP 403: Forbidden" >&2; exit 1; }
    [[ -f "$d/assets/$name" ]] || { echo "no assets match the file pattern" >&2; exit 1; }
    if [[ "${STUB_DOWNLOAD_CORRUPT:-}" == "$name" ]]; then echo corrupt > "$(option --dir)/$name"; else cp "$d/assets/$name" "$(option --dir)/"; fi ;;
  "run list")
    [[ "${STUB_CI:-green}" == broken ]] && { echo "HTTP 401: Bad credentials" >&2; exit 1; }
    runs='[' sep=
    add() { # add <id> <event> <status> [minutes]; `--status success` = a completed run (30 minutes unless given)
      [[ -z "$(option --event)" || "$(option --event)" == "$2" ]] || return 0
      [[ -z "$(option --status)" || "$(option --status)" == "$3" || "$(option --status)$3" == successcompleted ]] || return 0
      runs+="$sep{\"databaseId\":$1,\"event\":\"$2\",\"status\":\"$3\",\"createdAt\":\"2026-12-04T10:00:00Z\",\"updatedAt\":\"2026-12-04T10:$(printf %02d "${4:-30}"):00Z\"}"; sep=,
    }
    # STUB_CI_SKIPPED_RUNS: two 1-minute nightlies that skipped everything (they conclude success too)
    if [[ -n "${STUB_CI_SKIPPED_RUNS:-}" && -z "$(option --commit)" ]]; then add 101 schedule completed 1; add 102 schedule completed 1; fi
    [[ "${STUB_CI:-green}" != green ]] || add 100 schedule completed
    if [[ -n "${STUB_CI_INFLIGHT:-}" ]]; then
      if [[ -f "$STORE/watched-800" ]]; then add 800 workflow_dispatch completed; else add 800 workflow_dispatch in_progress; fi
    fi
    if [[ -f "$STORE/dispatched" ]]; then
      add 900 workflow_dispatch completed
      if [[ -n "${STUB_CI_NIGHTLY:-}" ]]; then
        if [[ -f "$STORE/watched-901" ]]; then add 901 schedule completed; else add 901 schedule in_progress; fi
      fi
    fi
    echo "$runs]" | filter ;;
  "run view")
    case "$3" in 100 | 901) c=success ;; 900) c=${STUB_CI_DISPATCH:-success} ;; 800) c=${STUB_CI_INFLIGHT:-failure} ;; *) c=failure ;; esac
    s=completed
    if [[ "$(option --json)" == *status* ]]; then # the wait's poll: run 900 is in progress for STUB_CI_PENDING polls
      [[ -z "${STUB_CI_VIEW_BROKEN:-}" ]] || { echo "HTTP 401: Bad credentials" >&2; exit 1; }
      n=$(cat "$STORE/polls-$3" 2> /dev/null || echo 0); echo $((n + 1)) > "$STORE/polls-$3"
      if [[ "$3" == 900 ]] && ((n < ${STUB_CI_PENDING:-0})); then s=in_progress; fi
      touch "$STORE/watched-$3"
    fi
    if [[ "$s" == completed ]]; then test_job="{\"name\":\"test\",\"status\":\"completed\",\"conclusion\":\"$c\"}"; else
      test_job='{"name":"test","status":"in_progress","conclusion":""}'
    fi
    echo "{\"status\":\"$s\",\"conclusion\":\"$c\",\"jobs\":[{\"name\":\"gate\",\"status\":\"completed\",\"conclusion\":\"success\"},$test_job]}" | filter ;;
  "workflow run") touch "$STORE/dispatched" ;;
  *) echo "gh stub: unexpected $*" >&2; exit 2 ;;
esac
STUB

# App Store Connect (asc, #440): $STORE/asc/{uploaded/<build>,notes,groups,submitted}. Builds on TestFlight: those
# uploaded plus STUB_ASC_BUILDS ("<number>:<uploadedDate>" words; default build 1, an Xcode Cloud one).
# STUB_ASC_NO_GROUP: no external group Public. STUB_ASC_NO_CONTACT / STUB_ASC_NO_TEST_INFO: Beta App Review details /
# Test Information unset. STUB_ASC_BROKEN: every call fails (signed out). STUB_ASC_SUBMIT_FAIL: the review submission
# fails. STUB_ASC_VIEW_BROKEN: reading a build's review submission fails (not a 404). STUB_ASC_PROCESSING_FAIL: processing ends INVALID.
cat > "$bin/asc" << 'STUB'
#!/usr/bin/env bash
echo "asc $*" >> "$STUB_LOG"
echo "asc-env key=${ASC_KEY_ID:-} issuer=${ASC_ISSUER_ID:-} path=${ASC_PRIVATE_KEY_PATH:-} profile=${ASC_PROFILE:-} bypass=${ASC_BYPASS_KEYCHAIN:-}" >> "$STUB_LOG"
[[ -z "${STUB_ASC_BROKEN:-}" ]] || { echo "Error: unauthorized (401)" >&2; exit 1; }
args=("$@")
option() { local i; for ((i = 0; i < ${#args[@]}; i++)); do [[ "${args[i]}" == "$1" ]] && echo "${args[i + 1]}"; done; }
a="$STORE/asc"; mkdir -p "$a/uploaded"
[[ "$1" == --profile ]] && shift 2
case "$1 $2 ${3:-}" in
  "builds list "*)
    json='[' sep=
    for b in ${STUB_ASC_BUILDS-1:2026-12-01T01:42:50-08:00}; do
      json+="$sep{\"id\":\"b${b%%:*}\",\"attributes\":{\"version\":\"${b%%:*}\",\"uploadedDate\":\"${b#*:}\"}}"; sep=,
    done
    for f in "$a"/uploaded/*; do
      [[ -e "$f" ]] || continue
      json+="$sep{\"id\":\"b$(basename "$f")\",\"attributes\":{\"version\":\"$(basename "$f")\",\"uploadedDate\":\"2026-12-02T10:00:00Z\"}}"; sep=,
    done
    echo "{\"data\":$json]}" ;;
  "testflight groups list")
    public=',{"id":"g2","attributes":{"name":"Public","isInternalGroup":false}}'
    [[ -z "${STUB_ASC_NO_GROUP:-}" ]] || public=
    beta=',{"id":"g3","attributes":{"name":"Beta","isInternalGroup":false}}' # (#1274: STUB_ASC_NO_BETA_GROUP drops it)
    [[ -z "${STUB_ASC_NO_BETA_GROUP:-}" ]] || beta=
    echo "{\"data\":[{\"id\":\"g1\",\"attributes\":{\"name\":\"Internal\",\"isInternalGroup\":true}}$public$beta]}" ;;
  "testflight review view")
    if [[ -n "${STUB_ASC_NO_CONTACT:-}" ]]; then
      echo '{"data":[{"attributes":{"contactEmail":null,"contactFirstName":null,"contactLastName":null,"contactPhone":null}}]}'
    else
      echo '{"data":[{"attributes":{"contactEmail":"a@example.com","contactFirstName":"A","contactLastName":"B","contactPhone":"+1 555"}}]}'
    fi ;;
  "testflight app-localizations list")
    if [[ -n "${STUB_ASC_NO_TEST_INFO:-}" ]]; then echo '{"data":[]}'; else
      echo '{"data":[{"attributes":{"locale":"en-US","description":"An IDE","feedbackEmail":"a@example.com"}}]}'
    fi ;;
  "builds wait "*)
    n=$(option --build-number)
    [[ -e "$a/uploaded/$n" ]] || { echo "Error: no build $n" >&2; exit 1; }
    [[ -z "${STUB_ASC_PROCESSING_FAIL:-}" ]] || { echo "Error: build $n processing ended INVALID" >&2; exit 1; }
    echo "{\"data\":{\"id\":\"b$n\",\"attributes\":{\"processingState\":\"VALID\"}}}" ;;
  "builds info "*)
    n=$(option --build-number)
    [[ -e "$a/uploaded/$n" ]] || { echo "Error: no build $n" >&2; exit 1; }
    echo "{\"data\":{\"id\":\"b$n\",\"attributes\":{\"version\":\"$n\"}}}" ;;
  "builds test-notes list")
    if [[ -f "$a/notes" ]]; then echo '{"data":[{"id":"n1","attributes":{"locale":"en-US"}}]}'; else echo '{"data":[]}'; fi ;;
  "builds test-notes create" | "builds test-notes update")
    [[ "$3" == update || ! -f "$a/notes" ]] || { echo "Error: already exists (409)" >&2; exit 1; }
    printf '%s\n' "$(option --whats-new)" > "$a/notes"; echo "$3" >> "$a/notes-calls" ;;
  "builds groups list") # asc's own shape (not JSON:API), as it answered build 1154 (#1191)
    json='[{"id":"g0","name":"Internal","type":"internal"}' sep=,
    while IFS= read -r g; do [[ -n "$g" ]] || continue; json+="$sep{\"id\":\"g1\",\"name\":\"$g\",\"type\":\"external\"}"; done < <(cat "$a/groups" 2> /dev/null)
    echo "{\"buildId\":\"$(option --build-id)\",\"complete\":true,\"groups\":$json]}" ;;
  "builds add-groups "*) echo "$(option --group)" >> "$a/groups" ;;
  "builds beta-app-review-submission view")
    [[ -z "${STUB_ASC_VIEW_BROKEN:-}" ]] || { echo "Error: internal server error (500)" >&2; exit 1; }
    if [[ ! -f "$a/submitted" && -n "${STUB_ASC_VIEW_EMPTY:-}" ]]; then # a newer asc: exit 0, a notice on stderr (#1447)
      echo "No beta app review submission exists for build $(option --build-id)." >&2
      echo '{"data":null}'; exit 0
    fi
    [[ -f "$a/submitted" ]] || {
      echo "Error: builds beta-app-review-submission view: no beta app review submission found for build \"$(option --build-id)\"" >&2
      exit 4
    }
    echo '{"data":{"id":"s1","attributes":{"betaReviewState":"WAITING_FOR_REVIEW"}}}' ;;
  "testflight review submit")
    [[ -z "${STUB_ASC_SUBMIT_FAIL:-}" ]] || { echo "Error: missing test information (409)" >&2; exit 1; }
    touch "$a/submitted"; echo '{"data":{"id":"s1"}}' ;;
  *) echo "asc stub: unexpected $*" >&2; exit 2 ;;
esac
STUB

cat > "$bin/dsyms" << 'STUB'
#!/usr/bin/env bash
echo "dsyms $* | kept in $PERCOLATOR_DSYMS_DIR" >> "$STUB_LOG"
[[ -z "${STUB_DSYMS_FAIL:-}" ]] || { echo "error: no dSYM for percolatord" >&2; exit 1; }
mkdir -p "$PERCOLATOR_DSYMS_DIR"; echo "dsyms of $4" > "$PERCOLATOR_DSYMS_DIR/Percolator-$4.dSYMs.zip"
STUB

printf '#!/usr/bin/env bash\necho "spctl $*" >> "$STUB_LOG"\n' > "$bin/spctl"
printf '#!/usr/bin/env bash\necho "sleep $*" >> "$STUB_LOG"\n' > "$bin/sleep"
# The website (#1181): logs its args and the HEAD it deploys; STUB_WEBSITE_FAIL makes it fail.
cat > "$bin/website" << 'STUB'
#!/usr/bin/env bash
echo "website $* | head=$(git -C "$PERCOLATOR_RELEASE_ROOT" rev-parse HEAD)" >> "$STUB_LOG"
[[ -z "${STUB_WEBSITE_FAIL:-}" ]] || { echo "wrangler: not logged in" >&2; exit 1; }
STUB
chmod +x "$bin/"* "$sparkle/"*

git_() { git -C "$repo" "$@"; }

proto() { # proto <current> <minimumPeer>: ProtocolVersion.swift as the package writes it
  local dir="$repo/packages/PercolatorProtocol/Sources/PercolatorProtocol"
  mkdir -p "$dir"
  cat > "$dir/ProtocolVersion.swift" << SWIFT
public enum ProtocolVersion {
    public static let current = $1
    /// The oldest peer \`current\` this build accepts.
    public static let minimumPeer = $2
    public static let window = ProtocolWindow(current: current, minimumPeer: minimumPeer)
}
SWIFT
}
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
commit_all() { git_ add -A; git_ commit -q -m "$1"; git_ push -q origin HEAD:refs/heads/main; }
fragment() { # fragment <name> <line>: a pending note, committed so the tree stays clean
  mkdir -p "$repo/release-notes/next"; printf '%s\n' "$2" > "$repo/release-notes/next/$1.txt"; commit_all "note $1"
}

make_repo() { # make_repo [value after `PERCOLATOR_SU_PUBLIC_KEY = `] [extra xcconfig line before it]
  rm -rf "$repo" "$origin" "$store"; mkdir -p "$repo/apps/mac/Config" "$store/rel"
  git init -q "$repo"; git init -q --bare "$origin"
  git_ config user.name Test; git_ config user.email test@example.com
  git_ config commit.gpgsign false; git_ config tag.gpgsign false
  git_ remote add origin "$origin"
  echo 'build/' > "$repo/.gitignore"
  git_ add .gitignore; git_ commit -q -m one
  cat > "$repo/apps/mac/Config/Percolator.xcconfig" << XCCONFIG
// The app target's settings.
${2-}
PERCOLATOR_SU_PUBLIC_KEY = ${1-testPublicKey=}
XCCONFIG
  printf '// Project settings.\nMARKETING_VERSION = 0.1\nCURRENT_PROJECT_VERSION = 1\n' > "$repo/apps/mac/Config/Project.xcconfig"
  cp "$here/../../apps/mac/"{Release,App}.entitlements "$repo/apps/mac/"
  mkdir -p "$repo/apps/ios/Config"
  printf '// iOS project settings.\nMARKETING_VERSION = 0.1\nCURRENT_PROJECT_VERSION = 1\n' > "$repo/apps/ios/Config/Project.xcconfig"
  proto 163 163
  mkdir -p "$repo/release-notes"; printf 'mac\nios\n' > "$repo/release-notes/platforms"
  for v in 26.1 26.2 26.2.1 26.3 27.1; do notes_file "$v"; done
  notes_file 26.9 "$(printf '## INTERNAL\n- Rework the sidebar model (#99)')"
  mkdir -p "$repo/release-notes/ios"
  printf '## NEW\n- Answer approvals from the notification (#1130)\n\n## INTERNAL\n- Push plumbing (#1128)\n' > "$repo/release-notes/ios/26.2.md"
  commit_all "three"
  known_tags=
}

run() { # run [env assignments...] -- <release.sh args>; sets $status, the calls in $work/log, the output in $work/out
  local assignments=()
  while [[ "$1" != -- ]]; do assignments+=("$1"); shift; done
  shift
  : > "$work/log"
  base=$(git_ rev-parse HEAD)
  env STUB_LOG="$work/log" STORE="$store" PERCOLATOR_RELEASE_ROOT="$repo" SPARKLE_BIN="$sparkle" \
    XCODEBUILD="$bin/xcodebuild" CODESIGN="$bin/codesign" XCRUN="$bin/xcrun" HDIUTIL="$bin/hdiutil" SPCTL="$bin/spctl" \
    SECURITY="$bin/security" CURL="$bin/curl" GH="$bin/gh" DSYMS="$bin/dsyms" PERCOLATOR_RELEASE_SLEEP="$bin/sleep" \
    ASC="$bin/asc" PERCOLATOR_ASC_KEY_PATH="$work/AuthKey_TEST.p8" WEBSITE="$bin/website" \
    PERCOLATOR_RELEASE_REPO=owner/app PERCOLATOR_RELEASE_CI_POLLS=3 \
    ${assignments[@]+"${assignments[@]}"} "$script" "$@" > "$work/out" 2>&1 < /dev/null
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
no_tag() { [[ "$(git_ tag --list "mac/*" | tr '\n' " ")" == "$known_tags" ]]; }
no_push() { [[ "$(git -C "$origin" rev-parse main)" == "$base" && -z "$(git -C "$origin" tag --list 'mac/*')" ]]; }
# (#1388) The release commit is on main, nothing tagged or published: what a failure after landing leaves.
landed_untagged() { # landed_untagged <platform>
  [[ "$(git_ rev-parse HEAD)" == "$(git -C "$origin" rev-parse main)" && -z "$(git_ status --porcelain)" &&
    "$(git_ log -1 --format=%s)" == "chore: release Percolator "* && -z "$(git -C "$origin" tag --list "$1/*")" ]]
}
move_main() { # move_main [file content]: another session lands a commit (with a file: path, then its content)
  rm -rf "$work/other"; git clone -q "$origin" "$work/other"
  if [[ -n "${1:-}" ]]; then mkdir -p "$(dirname "$work/other/$1")"; printf '%s\n' "$2" > "$work/other/$1"; git -C "$work/other" add -A; fi
  git -C "$work/other" -c user.name=O -c user.email=o@example.com commit -q --allow-empty -m moved
  git -C "$work/other" push -q origin HEAD:main
}
no_github() { ! grep -q -e '^gh release' -e '^gh api -X' "$work/log"; }
rolled_back() { [[ "$(git_ rev-parse HEAD)" == "$base" && -z "$(git_ status --porcelain)" ]] && no_tag; }
refuses() { # refuses <description> [env...] -- <args>
  local description=$1; shift
  run "$@"
  ((status != 0)) && no_archive && no_push && no_github && no_tag; check "refuses $description before building" $?
}
stops() { # stops <description> <expected error pattern> [env...] : fails after its commit landed, untagged, saying why
  local description=$1 reason=$2; shift 2
  run "$@" -- mac --version 26.2
  ((status != 0)) && no_github && no_tag && landed_untagged mac && grep -q -e "$reason" "$work/out"
  check "$description stops the release, its commit on main without a tag" $?
}
releases() { ls "$store/rel" | wc -l | tr -d ' '; }
rel() { echo "$store/rel/$(ls "$store/rel" | head -1)"; }
public() { PERCOLATOR_RELEASE_ROOT="$repo" "$here/../release-notes/read.sh" mac "$1"; }
history() { PERCOLATOR_RELEASE_ROOT="$repo" "$here/../release-notes/history.sh" mac "$1"; }

# A dry run: every gate and the build, then the release commit and tag are dropped
make_repo
build=$(($(git_ rev-list --count HEAD) + 1))
dist="$repo/build/release/26.2"
run -- mac --version 26.2 --dry-run
check "a dry run exits 0" $((status == 0 ? 0 : 1))
in_order '^gh run list' '^xcodebuild archive' '^xcodebuild -exportArchive' '^codesign --verify' '^dsyms collect' \
  '^xcrun notarytool submit' '^xcrun stapler staple' '^hdiutil create' '^generate_appcast'
check "CI, archive, export, verify, dSYMs, notarize, staple, dmg, appcast run in order" $?
no_push && no_github && rolled_back; check "a dry run pushes nothing, creates no release and leaves no commit or tag" $?
grep -q 'dry run: dropped the release commit and mac/26.2' "$work/out"; check "a dry run says it dropped them" $?
grep -q 'Percolator-26.2.zip' "$work/out" && grep -q "Percolator-$build.dSYMs.zip" "$work/out"
check "a dry run names what a release uploads" $?
grep -q "^xcodebuild archive.* CURRENT_PROJECT_VERSION=$build\( \|$\)" "$work/log"
check "the build number is the release commit's commit count ($build)" $?
! grep -q '^xcodebuild archive.*MARKETING_VERSION' "$work/log"; check "the version isn't passed: the release commit's xcconfig has it" $?
grep -q '^xcodebuild archive.*-configuration Release' "$work/log" &&
  grep -q '^xcodebuild archive.*CODE_SIGN_STYLE=Manual' "$work/log" &&
  grep -q '^xcodebuild archive.*CODE_SIGN_IDENTITY=Developer ID Application ' "$work/log" &&
  grep -q '^xcodebuild archive.*DEVELOPMENT_TEAM=THP5S299RN' "$work/log" &&
  grep -q '^xcodebuild archive.*OTHER_CODE_SIGN_FLAGS=--timestamp' "$work/log" &&
  grep -q "^xcodebuild archive.*-clonedSourcePackagesDirPath $repo/build/release/SourcePackages" "$work/log"
check "the archive is a Release build signed with Developer ID for the team" $?
grep -q "^xcodebuild archive -project $repo/apps/mac/.* -disableAutomaticPackageResolution " "$work/log"
check "the Mac archive builds the committed Package.resolved, never re-resolving (#1216)" $?
grep -q 'developer-id' "$dist/ExportOptions.plist" && grep -q 'THP5S299RN' "$dist/ExportOptions.plist"
check "ExportOptions.plist asks for developer-id with the team" $?
[[ $(grep -c '^codesign --verify --deep --strict' "$work/log") -ge 3 ]]; check "the app and its helpers are verified" $?
grep -q "^xcrun notarytool submit .*--keychain-profile percolator-notary --keychain $login_keychain --wait" "$work/log"
check "notarization uses the default login in the login keychain file and waits" $?
grep -q '^xcrun notarytool submit .*\.dmg' "$work/log" && grep -q '^xcrun stapler staple .*\.dmg' "$work/log"
check "the dmg is notarized and stapled" $?
grep -q '^codesign .*--sign FEDCBA9876543210FEDCBA9876543210FEDCBA98 .*--timestamp.*\.dmg' "$work/log"
check "the dmg is signed with the Developer ID identity's hash" $?
grep -q 'signed as Developer ID Application: Hugo Sousa (THP5S299RN)' "$work/out"; check "the identity's name is shown" $?
grep -q '^generate_keys -p' "$work/log" && in_order '^xcodebuild archive' '^generate_keys -p' '^xcodebuild -exportArchive'
check "the Keychain's EdDSA key is read between the archive and the export" $?
in_order '^curl' '^xcodebuild archive' && grep -q "^curl -fsSL .*$feed" "$work/log"
check "the live appcast is fetched through the redirect before the archive" $?
grep -q '^spctl -a -t exec' "$work/log" && grep -q '^spctl -a -t open --context context:primary-signature' "$work/log"
check "Gatekeeper assesses the app and the dmg" $?
grep -q '^generate_appcast.*--download-url-prefix https://github.com/owner/app/releases/download/mac/26.2/ ' "$work/log" &&
  grep -q '^generate_appcast.*--maximum-versions 1 ' "$work/log"
check "the appcast has only this item, its enclosure at this release's download URL" $?
grep -q '^generate_appcast.*| files: Percolator-26.2.md Percolator-26.2.zip | existing=no' "$work/log"
check "only the zip and its notes are in the appcast folder (the live appcast isn't merged)" $?
grep -q '^generate_appcast.*--embed-release-notes' "$work/log"; check "public notes are embedded" $?
cmp -s <(history 26.2) "$dist/updates/Percolator-26.2.md" && grep -q '^## Earlier in 26.x$' "$dist/updates/Percolator-26.2.md" &&
  grep -q '^### 26.1$' "$dist/updates/Percolator-26.2.md" && grep -q '^- Browser tabs in sessions$' "$dist/updates/Percolator-26.2.md"
check "the appcast notes are the public text, then the year's earlier releases (#1235)" $?
! grep -q -e INTERNAL -e 'sidebar' -e '(#' "$dist/updates/Percolator-26.2.md"; check "no INTERNAL section or issue refs in the appcast notes" $?
listing=$(unzip -l "$dist/updates/Percolator-26.2.zip")
grep -q 'Percolator.app/Contents/Info.plist' <<< "$listing"; check "the zip holds Percolator.app" $?
grep -q "^dsyms collect $dist/Percolator.xcarchive $dist/export/Percolator.app $build | kept in $repo/build/dsyms\$" "$work/log"
check "the archive's dSYMs are kept in the root's build/dsyms" $?
[[ ! -e "$dist/built" ]]; check "a dry run's build can't be published (no built mark)" $?
grep -q 'Releasing Percolator 26.2' "$work/out"; check "the version is announced" $?

# A release: commit + tag, build, push, draft, upload, publish
make_repo
build=$(($(git_ rev-list --count HEAD) + 1))
run -- mac --version 26.2
check "a release exits 0" $((status == 0 ? 0 : 1))
in_order '^xcodebuild archive' '^gh release create mac/26.2 ' '^gh release upload mac/26.2 ' '^gh api -X PATCH '
check "build, then draft, upload, publish" $?
commit=$(git_ rev-parse HEAD)
[[ "$(git_ rev-parse HEAD^)" == "$base" && "$(git -C "$origin" rev-parse main)" == "$commit" ]]
check "one release commit on main, pushed" $?
[[ "$(git_ log -1 --format=%s)" == "chore: release Percolator 26.2 for Mac" ]]; check "the release commit names the release" $?
[[ "$(git_ show HEAD:apps/mac/Config/Project.xcconfig | grep MARKETING_VERSION)" == "MARKETING_VERSION = 26.2" ]] &&
  [[ "$(git_ diff --name-only HEAD^ HEAD)" == apps/mac/Config/Project.xcconfig ]]
check "the release commit sets MARKETING_VERSION in the xcconfig" $?
[[ $(git -C "$origin" cat-file -t mac/26.2) == tag && "$(git -C "$origin" rev-parse "mac/26.2^{commit}")" == "$commit" ]]
check "the annotated tag mac/26.2 is on the release commit, pushed" $?
[[ $(git_ tag -l --format='%(contents:subject)' mac/26.2) == "Percolator 26.2" ]]; check "the tag message names the release" $?
[[ "$(git_ rev-list --count HEAD)" == "$build" ]] && grep -q "CURRENT_PROJECT_VERSION=$build" "$work/log"
check "the build number is the tagged commit's count" $?
r=$(rel)
[[ "$(releases)" == 1 && "$(cat "$r/tag")" == mac/26.2 && "$(cat "$r/draft")" == false && "$(cat "$store/latest")" == "$(basename "$r")" ]]
check "one GitHub Release for mac/26.2, published as latest" $?
[[ "$(ls "$r/assets" | LC_ALL=C sort | tr '\n' ' ')" == "$(printf '%s\n' "Percolator-$build.dSYMs.zip" Percolator-26.2.dmg Percolator-26.2.zip Percolator.dmg appcast.xml | LC_ALL=C sort | tr '\n' ' ')" ]]
check "the zip, the DMG, Percolator.dmg, appcast.xml and the dSYMs are its assets" $?
cmp -s "$r/assets/Percolator.dmg" "$dist/Percolator-26.2.dmg" && cmp -s "$r/assets/Percolator-26.2.zip" "$dist/updates/Percolator-26.2.zip" &&
  cmp -s "$r/assets/appcast.xml" "$dist/updates/appcast.xml"
check "the uploaded assets are the built files" $?
cmp -s "$r/notes" <(history 26.2); check "the release's notes are the appcast's text, earlier releases included (#1235)" $?
grep -q '^gh release create mac/26.2 --repo owner/app --draft --verify-tag ' "$work/log"; check "the release is a draft of the pushed tag" $?
grep -q '^gh api -X PATCH repos/owner/app/releases/1 -F draft=false -f make_latest=true' "$work/log"; check "publishing marks it latest" $?
grep -q 'CI is green' "$work/out" && ! grep -q '^gh workflow run' "$work/log"; check "a green CI run for HEAD needs no dispatch" $?
grep -q "^gh run list --repo owner/app --workflow CI --commit $(git_ rev-parse HEAD) " "$work/log"; check "CI is read for the release commit" $?
[[ -z "$(git_ status --porcelain)" ]]; check "the tree is clean after a release" $?
grep -q 'notes are committed' "$work/out"; check "committed notes are frozen already: no review" $?
in_order '^gh api -X PATCH ' '^website deploy ' && grep -q "^website deploy | head=$commit\$" "$work/log"
check "a published Mac release deploys the website from the release commit (#1181)" $?
grep -q 'Refreshing the website' "$work/out"; check "the website deploy is announced" $?

# The website deploy (#1181): skippable, and its failure never fails a published release
make_repo
run -- mac --version 26.2 --no-website
((status == 0)) && [[ "$(cat "$(rel)/draft")" == false ]] && ! grep -q '^website' "$work/log" &&
  grep -q 'scripts/website.sh deploy' "$work/out"
check "--no-website publishes without deploying the website, saying how to" $?
make_repo
run STUB_WEBSITE_FAIL=1 -- mac --version 26.2
((status == 0)) && [[ "$(cat "$(rel)/draft")" == false ]] && grep -q '^website deploy' "$work/log" &&
  grep -q "warning: .*website.*scripts/website.sh deploy" "$work/out"
check "a failed website deploy warns and the published release still exits 0" $?
run -- mac --version 26.2.1 --dry-run
((status == 0)) && ! grep -q '^website' "$work/log"; check "a dry run never deploys the website" $?

run -- mac
((status == 0)) && no_archive && ! grep -q '^gh release upload' "$work/log" && grep -q 'already published' "$work/out"
check "a re-run of a published release (HEAD tagged) does nothing" $?
run -- mac --version 26.2 --dry-run
((status != 0)) && grep -q 'tag mac/26.2 already exists' "$work/out"; check "a dry run of a tagged version is refused" $?
run -- mac --version 26.1
((status != 0)) && no_archive && grep -q "isn't greater than the released mac/26.2" "$work/out"
check "a version below a released one is refused" $?
run -- mac --version 26.2.1 --dry-run
check "a patch version YY.N.P after its release" $((status == 0 ? 0 : 1))

# An interrupted upload completes on a re-run, sending only what's missing, never rebuilding
make_repo
run STUB_UPLOAD_DIE_ON=appcast.xml -- mac --version 26.2
r=$(rel)
((status != 0)) && [[ "$(cat "$r/draft")" == true && -n "$(git -C "$origin" tag --list mac/26.2)" ]]
check "a failed upload leaves the tag pushed and the release a draft" $?
grep -q 're-run to send' "$work/out"; check "the failed upload says to re-run" $?
sent=$(grep -c '^gh release upload' "$work/log")
run -- mac
((status == 0)) && no_archive && [[ "$(cat "$r/draft")" == false && "$(releases)" == 1 ]]
check "the re-run publishes without rebuilding or a second release" $?
[[ "$(grep -c '^gh release upload' "$work/log")" == 2 ]] && grep -q '^gh release upload mac/26.2 .*/appcast.xml --repo owner/app --clobber' "$work/log" &&
  grep -q '^gh release upload mac/26.2 .*\.dSYMs\.zip --repo' "$work/log"
check "the re-run uploads only the half-uploaded asset and the one never sent" $?
[[ ! -e "$r/assets/appcast.xml.state" ]] && cmp -s "$r/assets/appcast.xml" "$repo/build/release/26.2/updates/appcast.xml"
check "the half upload is replaced by the whole file" $?
((sent == 4)); check "the first run sent the assets before the failure" $?

make_repo
run STUB_UPLOAD_FAIL="2 HTTP 502: Bad Gateway (https://uploads.github.com/)" -- mac --version 26.2
((status == 0)) && grep -q '^sleep 2$' "$work/log" && grep -q '^sleep 4$' "$work/log" && [[ "$(cat "$(rel)/draft")" == false ]]
check "a 5xx upload is retried with a growing wait" $?
make_repo
run STUB_UPLOAD_FAIL="1 HTTP 429: rate limited" -- mac --version 26.2
check "a 429 upload is retried" $((status == 0 ? 0 : 1))
make_repo
run STUB_UPLOAD_FAIL="9 To get started with GitHub CLI, please run:  gh auth login" -- mac --version 26.2
((status != 0)) && ! grep -q '^sleep' "$work/log" && [[ "$(cat "$(rel)/draft")" == true ]]
check "a signed-out upload isn't retried and nothing is published" $?
make_repo
run STUB_DIGEST=sha256:0000 -- mac --version 26.2
((status != 0)) && grep -q 'lacks a complete asset' "$work/out" && [[ "$(cat "$(rel)/draft")" == true ]]
check "an asset whose listed digest isn't the built one fails, unpublished" $?
make_repo
run STUB_CREATE=after -- mac --version 26.2
((status == 0)) && [[ "$(releases)" == 1 && "$(grep -c '^gh release create' "$work/log")" == 1 ]]
check "a create that failed after GitHub made the draft goes on with that one, never a second" $?
make_repo
run STUB_LIST_LAG=2 -- mac --version 26.2
((status == 0)) && [[ "$(releases)" == 1 && "$(cat "$(rel)/draft")" == false ]] && grep -q '^sleep ' "$work/log"
check "a new draft the release list shows only after a while is waited for, not created twice" $?
make_repo
run STUB_CREATE=before -- mac --version 26.2
((status != 0)) && [[ "$(releases)" == 0 ]] && grep -q "can't create the release mac/26.2" "$work/out" &&
  [[ -n "$(git -C "$origin" tag --list mac/26.2)" ]]
check "a failed create stops after the push; a re-run creates it" $?
run -- mac
((status == 0)) && no_archive && [[ "$(releases)" == 1 && "$(cat "$(rel)/draft")" == false ]]; check "... and the re-run publishes it" $?

# Deltas (#1145): the last 3 published Mac releases' zips, fetched into a cache (only what's missing, checked by
# digest), are generate_appcast's delta sources; the deltas are assets of this release
seed_release() { # seed_release <tag> [draft] [no-zip]: a release already on GitHub
  local d v=${1#*/}
  d="$store/rel/$(($(ls "$store/rel" | wc -l) + 1))"
  mkdir -p "$d/assets"; echo "$1" > "$d/tag"; echo "${2:-false}" > "$d/draft"
  [[ "${3:-}" == no-zip ]] || echo "zip of $v" > "$d/assets/Percolator-$v.zip"
  echo "dmg of $v" > "$d/assets/Percolator-$v.dmg"
}
rel_of() { local d; for d in "$store"/rel/*; do [[ "$(cat "$d/tag")" == "$1" ]] && echo "$d"; done; }
downloads() { grep '^gh release download' "$work/log" | sed 's/^gh release download \([^ ]*\) .*/\1/' | LC_ALL=C sort | tr '\n' ' '; }
cache="$repo/build/release/archives"
make_repo
for t in mac/25.1 mac/25.2 mac/25.3 mac/25.4; do seed_release "$t"; done
seed_release mac/25.5 true
seed_release ios/25.9
run -- mac --version 26.2
check "a release with earlier ones exits 0" $((status == 0 ? 0 : 1))
[[ "$(downloads)" == "mac/25.2 mac/25.3 mac/25.4 " ]] && grep -q '^gh release download mac/25.4 --repo owner/app --pattern Percolator-25.4.zip ' "$work/log"
check "the zips of the 3 newest published Mac releases are fetched (no draft, no other app, not older)" $?
in_order '^gh release download' '^xcodebuild archive' '^generate_appcast'
check "they're fetched before the build" $?
grep -q '^generate_appcast.*--maximum-deltas 3 ' "$work/log" &&
  grep -q '^generate_appcast.*| files: Percolator-25.2.zip Percolator-25.3.zip Percolator-25.4.zip Percolator-26.2.md Percolator-26.2.zip |' "$work/log"
check "generate_appcast makes up to 3 deltas from them" $?
r=$(rel_of mac/26.2)
[[ "$(ls "$r/assets" | grep -c '\.delta$')" == 3 ]] && cmp -s "$r/assets/Percolator26.2-25.2.delta" "$repo/build/release/26.2/updates/Percolator26.2-25.2.delta" &&
  ! ls "$r/assets" | grep -q -e '^Percolator-25' -e old_updates
check "the deltas are uploaded to this release, the old zips aren't" $?
grep -q ' Percolator26.2-25.4.delta$' "$repo/build/release/26.2/assets.sha256"; check "the deltas are in the verified manifest" $?
[[ "$(ls "$cache" | tr '\n' ' ')" == "Percolator-25.2.zip Percolator-25.3.zip Percolator-25.4.zip " ]] &&
  cmp -s "$cache/Percolator-25.3.zip" "$(rel_of mac/25.3)/assets/Percolator-25.3.zip"
check "the fetched zips stay cached, intact after generate_appcast" $?
echo stale > "$cache/Percolator-25.1.zip"
echo tampered >> "$cache/Percolator-25.3.zip"
run -- mac --version 26.3 --dry-run
((status == 0)) && [[ "$(downloads)" == "mac/25.3 mac/26.2 " ]]
check "a later release fetches only what the cache lacks or holds changed" $?
[[ "$(ls "$cache" | tr '\n' ' ')" == "Percolator-25.3.zip Percolator-25.4.zip Percolator-26.2.zip " ]] &&
  cmp -s "$cache/Percolator-25.3.zip" "$(rel_of mac/25.3)/assets/Percolator-25.3.zip"
check "the cache keeps only the last 3, the changed one replaced" $?

make_repo
seed_release mac/25.3 false no-zip; seed_release mac/25.4; seed_release mac/25.5
run STUB_DOWNLOAD_FAIL=Percolator-25.4.zip -- mac --version 26.2 --dry-run
((status == 0)) && grep -q 'no delta from 25.3: mac/25.3 has no complete Percolator-25.3.zip' "$work/out" &&
  grep -q 'no delta from 25.4: downloading Percolator-25.4.zip failed' "$work/out"
check "a release without its zip or a failed download gives no delta, with a warning" $?
[[ "$(ls "$repo/build/release/26.2/assets" | grep '\.delta$')" == Percolator26.2-25.5.delta &&
  "$(ls "$cache" | tr '\n' ' ')" == "Percolator-25.5.zip " ]]
check "... the rest still give theirs, and nothing broken is cached" $?
rm -rf "$cache"
run STUB_DOWNLOAD_CORRUPT=Percolator-25.5.zip -- mac --version 26.2 --dry-run
((status == 0)) && grep -q "no delta from 25.5: the downloaded Percolator-25.5.zip isn't the published one" "$work/out" &&
  [[ "$(ls "$cache" | tr '\n' ' ')" == "Percolator-25.4.zip " ]] &&
  [[ "$(ls "$repo/build/release/26.2/assets" | grep '\.delta$')" == Percolator26.2-25.4.delta ]]
check "a download with another digest gives no delta and isn't cached" $?

make_repo
seed_release mac/25.4
run STUB_UPLOAD_DIE_ON=Percolator26.2-25.4.delta -- mac --version 26.2
r=$(rel_of mac/26.2)
((status != 0)) && [[ "$(cat "$r/draft")" == true ]]; check "a failed delta upload leaves the release a draft" $?
run -- mac
((status == 0)) && no_archive && [[ "$(cat "$r/draft")" == false ]] &&
  grep -q '^gh release upload mac/26.2 .*/Percolator26.2-25.4.delta --repo' "$work/log" &&
  cmp -s "$r/assets/Percolator26.2-25.4.delta" "$repo/build/release/26.2/assets/Percolator26.2-25.4.delta"
check "... and the re-run sends the delta, then publishes" $?

make_repo
run STUB_LIST_FAIL=1 -- mac --version 26.2
((status != 0)) && no_archive && no_push && grep -q "can't list the releases of owner/app" "$work/out"
check "a release list that can't be read stops before the build" $?

# Resume never rebuilds: no verified build, or a changed asset, is refused
make_repo
run STUB_CREATE=before -- mac --version 26.2
rm -rf "$repo/build/release/26.2"
run -- mac
((status != 0)) && no_archive && grep -q 'publishing never rebuilds' "$work/out"; check "a tag without its verified build is refused" $?
make_repo
run STUB_CREATE=before -- mac --version 26.2
echo tampered >> "$repo/build/release/26.2/assets/Percolator.dmg"
run -- mac --version 26.2
((status != 0)) && no_archive && grep -q "isn't the file the build verified" "$work/out"; check "an asset changed after the build is refused" $?

# Landing (#1388): the release commit reaches main before CI and the build, so main may move from then on
make_repo
printf '#!/bin/sh\nexit 1\n' > "$origin/hooks/pre-receive"; chmod +x "$origin/hooks/pre-receive"
run -- mac --version 26.2
((status != 0)) && no_archive && no_push && no_github && rolled_back && grep -q "can't push the release commit" "$work/out"
check "a rejected landing drops the release commit, builds nothing" $?
rm "$origin/hooks/pre-receive"
run -- mac --version 26.2
check "... and the re-run releases" $((status == 0 ? 0 : 1))
make_repo
move="$(declare -f move_main); work='$work' origin='$origin'"
run "STUB_DURING_ARCHIVE=$move; move_main" -- mac --version 26.2
((status == 0)) && [[ "$(git -C "$origin" rev-parse 'mac/26.2^{commit}')" == "$(git_ rev-parse HEAD)" &&
  "$(git -C "$origin" rev-parse main^)" == "$(git_ rev-parse HEAD)" && "$(cat "$(rel)/draft")" == false ]]
check "main moving during the build changes nothing: the tag is the release commit's" $?
# Killed right after main took the commit, before the script goes on: what landed is never undone
make_repo
cat > "$bin/git-kill" << 'STUB'
#!/usr/bin/env bash
git "$@"; code=$?
[[ "$*" != *" push -q origin "*:refs/heads/main ]] || kill -TERM "$PPID"
exit $code
STUB
chmod +x "$bin/git-kill"
run GIT="$bin/git-kill" -- mac --version 26.2
((status != 0)) && no_archive && no_tag && landed_untagged mac; check "a release killed as its commit lands keeps it" $?
run -- mac --version 26.2
check "... and the re-run releases it" $((status == 0 ? 0 : 1))
# main moves between the release commit and its push: redone on the new main, once
make_repo
printf '#!/usr/bin/env bash\n[[ ! -e "%s" ]] || exit 0\ntouch "%s"\nunset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE\n%s\nmove_main\n' \
  "$work/moved" "$work/moved" "$move" > "$repo/.git/hooks/post-commit"; chmod +x "$repo/.git/hooks/post-commit"
rm -f "$work/moved"
run -- mac --version 26.2
((status == 0)) && [[ "$(git_ log -1 --format=%s HEAD^)" == moved && "$(git_ rev-list --count "$base..HEAD")" == 2 &&
  "$(git -C "$origin" rev-parse 'mac/26.2^{commit}')" == "$(git_ rev-parse HEAD)" && -z "$(git_ log --merges --format=%H)" ]]
check "main moving before the landing: the release commit is made again on the new main, history linear" $?
rm "$repo/.git/hooks/post-commit"
# HEAD behind main catches up; notes that landed since the review stop the release
make_repo
git_ rm -q release-notes/mac/26.2.md; fragment a "NEW mac: Fresh thing. (#300)"
run -- mac --version 26.2
move_main
run -- mac --version 26.2 --notes-approved
((status == 0)) && [[ "$(git_ log -1 --format=%s HEAD^)" == moved && -n "$(git -C "$origin" tag --list mac/26.2)" ]]
check "main moving during the notes review: HEAD catches up and the approved notes are released" $?
make_repo
git_ rm -q release-notes/mac/26.2.md; fragment a "NEW mac: Fresh thing. (#300)"
run -- mac --version 26.2
move_main release-notes/next/z.txt "NEW mac: Landed late. (#301)"
run -- mac --version 26.2 --notes-approved
((status != 0)) && no_archive && no_github && no_tag && [[ -z "$(git -C "$origin" tag --list)" ]] &&
  grep -q 'release-notes/next/z.txt' "$work/out" && [[ "$(git -C "$origin" log -1 --format=%s main)" == moved ]]
check "notes landing during the review stop the release before it lands" $?
# A tag that can't be pushed stays local with its build: the re-run pushes it, whatever main and HEAD did meanwhile
make_repo
printf '#!/bin/sh\nwhile read -r _ _ ref; do case "$ref" in refs/tags/*) exit 1 ;; esac; done\n' > "$origin/hooks/pre-receive"
chmod +x "$origin/hooks/pre-receive"
run -- mac --version 26.2
((status != 0)) && [[ -n "$(git_ tag --list mac/26.2)" ]] && landed_untagged mac && no_github &&
  grep -q 're-run scripts/release.sh mac' "$work/out"
check "a rejected tag push keeps the tag and its build" $?
rm "$origin/hooks/pre-receive"
commit=$(git_ rev-parse HEAD)
move_main
git_ reset -q --hard HEAD^
run -- mac --version 26.2
((status == 0)) && no_archive && [[ "$(git -C "$origin" rev-parse 'mac/26.2^{commit}')" == "$commit" && "$(cat "$(rel)/draft")" == false ]]
check "the re-run pushes the tag and publishes the same build, main and HEAD elsewhere" $?
# A failed release's commit stays on main: the same commit again, or a newer one holding the fix
make_repo
run STUB_NOTARY_FAIL=.zip -- mac --version 26.2
commit=$(git_ rev-parse HEAD)
run -- mac --status
grep -q -x '::state mac 26.2 committed' "$work/out"; check "--status: a landed release without its tag is committed" $?
move_main
run -- mac
((status == 0)) && [[ "$(git_ rev-parse HEAD)" == "$commit" && "$(git -C "$origin" rev-parse 'mac/26.2^{commit}')" == "$commit" ]]
check "a re-run after a failed build releases the same commit, main moved or not" $?
make_repo
run STUB_NOTARY_FAIL=.zip -- mac --version 26.2
echo fix > "$repo/fix.txt"; commit_all "the fix"
fragment late "FIXED mac: Late. (#302)"
run -- mac --version 26.2
((status != 0)) && no_archive && no_github && grep -q 'release-notes/next/late.txt' "$work/out"
check "releasing a landed version from a newer commit refuses notes still pending" $?
git_ rm -q release-notes/next/late.txt; commit_all "fold the note"
commit=$(git_ rev-parse HEAD)
run -- mac --version 26.2
((status == 0)) && [[ "$(git_ rev-parse HEAD)" == "$commit" && "$(git -C "$origin" rev-parse 'mac/26.2^{commit}')" == "$commit" ]] &&
  grep -q "CURRENT_PROJECT_VERSION=$(git_ rev-list --count HEAD)" "$work/log"
check "a landed version is released from the newer commit HEAD is on, with no second release commit" $?

# A failed release commit (a refusing hook) leaves the tree as it was
make_repo
printf '#!/bin/sh\nexit 1\n' > "$repo/.git/hooks/pre-commit"; chmod +x "$repo/.git/hooks/pre-commit"
run -- mac --version 26.2
((status != 0)) && no_archive && no_push && no_github && rolled_back && grep -q "can't make the release commit" "$work/out"
check "a release commit that fails restores the xcconfig and tags nothing" $?
rm "$repo/.git/hooks/pre-commit"

# CI gate
make_repo
run STUB_CI=none -- mac --version 26.2
((status == 0)) && in_order '^gh workflow run CI --repo owner/app --ref release-ci/mac-26.2' '^gh run view 900 .*status,jobs' '^xcodebuild archive' &&
  [[ -z "$(git -C "$origin" branch --list 'release-ci/*')" ]]
check "CI not green: dispatched on a branch at the release commit, waited for before building, the branch removed" $?
! grep -q '^gh run watch' "$work/log"; check "the CI wait polls, never a silent gh run watch (#1273)" $?
# A CI run already going for the commit (a killed release dispatched it, #1388) is waited for: a new dispatch would
# cancel it by concurrency.
make_repo
run STUB_CI=none STUB_CI_INFLIGHT=success -- mac --version 26.2
((status == 0)) && ! grep -q '^gh workflow run' "$work/log" && in_order '^gh run view 800 .*status,jobs' '^xcodebuild archive' &&
  grep -q '^::phase ci waiting https://github.com/owner/app/actions/runs/800' "$work/out"
check "a CI run in flight for HEAD is waited for, nothing dispatched" $?
make_repo
stops "an in-flight CI run that fails" "CI isn't green" STUB_CI=none STUB_CI_INFLIGHT=failure
no_archive && ! grep -q '^gh workflow run' "$work/log" && grep -q 'actions/runs/800' "$work/out"
check "a failed in-flight CI run is named, nothing dispatched" $?
for ended in cancelled skipped; do
  make_repo
  run STUB_CI=none STUB_CI_INFLIGHT=$ended -- mac --version 26.2
  ((status == 0)) && in_order '^gh run view 800 .*status,jobs' '^gh workflow run CI' '^gh run view 900 .*status,jobs' '^xcodebuild archive'
  check "an in-flight CI run that ends $ended: a new one is dispatched" $?
done
# Killed while CI runs: the commit is on main, the re-run waits for the run left behind
make_repo
: > "$work/log"; base=$(git_ rev-parse HEAD)
env STUB_LOG="$work/log" STORE="$store" PERCOLATOR_RELEASE_ROOT="$repo" SPARKLE_BIN="$sparkle" XCODEBUILD="$bin/xcodebuild" \
  CODESIGN="$bin/codesign" XCRUN="$bin/xcrun" HDIUTIL="$bin/hdiutil" SPCTL="$bin/spctl" SECURITY="$bin/security" \
  CURL="$bin/curl" GH="$bin/gh" DSYMS="$bin/dsyms" PERCOLATOR_RELEASE_SLEEP="$bin/sleep" WEBSITE="$bin/website" \
  PERCOLATOR_RELEASE_REPO=owner/app STUB_CI=none STUB_CI_PENDING=100000 \
  "$script" mac --version 26.2 > "$work/out" 2>&1 < /dev/null &
killed=$!
for ((i = 0; i < 300; i++)); do grep -q 'jobs done' "$work/out" && break; /bin/sleep 0.1; done
kill -TERM "$killed"; wait "$killed" 2> /dev/null
no_archive && landed_untagged mac && no_tag; check "a release killed while CI runs leaves its commit on main, untagged" $?
commit=$(git_ rev-parse HEAD)
rm -f "$store/dispatched"
run STUB_CI=none STUB_CI_INFLIGHT=success -- mac --version 26.2
((status == 0)) && ! grep -q '^gh workflow run' "$work/log" && [[ "$(git_ rev-parse HEAD)" == "$commit" ]]
check "... and the re-run waits for that CI run on the same commit" $?
# The wait (#1273): announced with the run's URL and an ETA from recent runs, then a progress line per poll.
make_repo
run STUB_CI=none STUB_CI_PENDING=2 -- mac --version 26.2
waiting=$(grep -n -m1 '^::phase ci waiting https://github.com/owner/app/actions/runs/900 eta=30m$' "$work/out" | cut -d: -f1)
first_progress=$(grep -n -m1 '^CI run 900: 1/2 jobs done, 1 pending' "$work/out" | cut -d: -f1)
((status == 0)) && [[ -n "$waiting" && -n "$first_progress" ]] && ((waiting < first_progress))
check "a CI wait is announced with its run URL and ETA before its first progress line" $?
[[ "$(grep -c '^::phase ci progress jobs=1/2$' "$work/out")" == 2 ]] &&
  [[ "$(grep -c '^sleep 60$' "$work/log")" -ge 2 ]] && grep -q '^::phase ci done' "$work/out"
check "a CI wait prints a progress line per minute's poll until the run completes" $?
grep -q -x '::phase preflight start' "$work/out" && grep -q -x '::phase archive start' "$work/out" &&
  grep -q -x '::phase notarize.app start' "$work/out" && grep -q -x '::phase notarize.dmg start' "$work/out" &&
  grep -q -x '::phase publish start' "$work/out" &&
  grep -q '^::phase release done https://github.com/owner/app/releases/tag/mac/26.2$' "$work/out"
check "every phase prints a ::phase marker, the end a release done line with the release URL" $?
make_repo
run STUB_CI=none STUB_CI_SKIPPED_RUNS=1 -- mac --version 26.2
((status == 0)) && grep -q '^::phase ci waiting .* eta=30m$' "$work/out"
check "the ETA leaves out runs that skipped everything (under 5 minutes)" $?
make_repo
run STUB_CI=none STUB_CI_VIEW_BROKEN=1 -- mac --version 26.2
((status == 0)) && grep -q "warning: can't read CI run 900" "$work/out" && grep -q '^xcodebuild archive' "$work/log"
check "an unreadable CI poll warns, then the outcome decides" $?
make_repo
refuses "unreadable CI runs (marker)" STUB_CI=broken -- mac --version 26.2
grep -q -x '::phase preflight failed exit=1' "$work/out"; check "unreadable CI runs fail the preflight, before anything lands" $?
make_repo
git_ tag -a mac/26.2 -m x
run -- mac --version 26.2
((status != 0)) && grep -q -x '::phase resume failed exit=1' "$work/out"; check "a failed resume is marked resume, not preflight" $?
make_repo
refuses "a zero heartbeat" PERCOLATOR_RELEASE_HEARTBEAT=0 -- mac --version 26.2
refuses "a non-numeric heartbeat" PERCOLATOR_RELEASE_HEARTBEAT=often -- mac --version 26.2
make_repo
stops "a dispatched CI whose tests were skipped (private repo)" "CI isn't green" STUB_CI=none STUB_CI_DISPATCH=skipped
no_archive; check "a dispatched CI whose tests were skipped (private repo) builds nothing" $?
grep -q "CI isn't green" "$work/out" && grep -q 'actions/runs/900' "$work/out"; check "the CI refusal names the run" $?
stops "a failed CI run" "CI isn't green" STUB_CI=none STUB_CI_DISPATCH=failure
no_archive; check "a failed CI run builds nothing" $?
refuses "unreadable CI runs" STUB_CI=broken -- mac --version 26.2
grep -q "can't read the CI runs" "$work/out"; check "the unreadable-CI refusal says why" $?
make_repo
make_repo
run STUB_CI=none STUB_CI_DISPATCH=cancelled STUB_CI_NIGHTLY=1 -- mac --version 26.2
((status == 0)) && in_order '^gh run view 900 .*status,jobs' '^gh run view 901 .*status,jobs' '^xcodebuild archive'
check "a dispatched run cancelled by a nightly for the same commit: that run is waited for instead" $?
make_repo
stops "a cancelled dispatched run with nothing else for the commit" "CI isn't green" STUB_CI=none STUB_CI_DISPATCH=cancelled
no_archive; check "a cancelled dispatched run with nothing else for the commit builds nothing" $?
make_repo
run STUB_CI=none -- mac --version 26.2 --dry-run
((status == 0)) && ! grep -q '^gh workflow run' "$work/log" && grep -q 'dry run: CI runs on the release commit' "$work/out"
check "a dry run runs no CI and says so" $?
make_repo
run STUB_CI=none -- mac --version 26.2 --ci-waived "hosted runner flakes, verified locally"
((status == 0)) && ! grep -q '^gh workflow run' "$work/log" && grep -q '^xcodebuild archive' "$work/log" &&
  grep -q "warning: CI isn't green for .*: waived (hosted runner flakes, verified locally)" "$work/out"
check "--ci-waived: CI not green, nothing dispatched, the release goes on and says so" $?
[[ "$(git_ tag --list --format='%(contents:body)' mac/26.2)" == "CI waived: hosted runner flakes, verified locally" ]]
check "--ci-waived: the tag records the reason" $?
make_repo
stops "a failed CI run, then waived" "CI isn't green" STUB_CI=none STUB_CI_DISPATCH=failure
[[ -n "$(git -C "$origin" branch --list 'release-ci/*')" ]]; check "a failed CI run keeps its branch (ci-retry.yml may re-run it)" $?
run STUB_CI=none STUB_CI_DISPATCH=failure -- mac --version 26.2 --ci-waived "known flake"
((status == 0)) && [[ -z "$(git -C "$origin" branch --list 'release-ci/*')" ]]; check "a waived re-run releases and removes the CI branch" $?
make_repo
run -- mac --version 26.2 --ci-waived "not needed"
((status == 0)) && grep -q 'CI is green' "$work/out" && [[ -z "$(git_ tag --list --format='%(contents:body)' mac/26.2)" ]]
check "--ci-waived with CI green: nothing waived, nothing recorded" $?
make_repo
refuses "--ci-waived without a reason" STUB_CI=none -- mac --version 26.2 --ci-waived
grep -q -- '--ci-waived needs a reason' "$work/out"; check "the missing-reason refusal says why" $?
refuses "--ci-waived with an empty reason" STUB_CI=none -- mac --version 26.2 --ci-waived " "

# Feedback for an agent driving a release (#1273): failure markers, heartbeats, --preflight-only, --status.
make_repo
stops "a failed CI run (marker)" "CI isn't green" STUB_CI=none STUB_CI_DISPATCH=failure
no_archive; check "a failed CI run (marker) builds nothing" $?
grep -q -x '::phase ci failed exit=1' "$work/out"; check "a failure prints a failed marker naming its phase" $?
make_repo
run STUB_NOTARY_DELAY=1.5 PERCOLATOR_RELEASE_HEARTBEAT=0.4 -- mac --version 26.2 --dry-run
((status == 0)) && grep -q '^::phase notarize.app progress elapsed=[0-9]*s$' "$work/out" &&
  grep -q 'status: Accepted' "$work/out"
check "a long notarization prints heartbeat lines while it waits, and its output still" $?
[[ -z "$(pgrep -f "$script mac --version 26.2" || true)" ]]; check "the heartbeat ends with its command" $?
# A killed release leaves no heartbeat ticking on (its ticker checks the script is alive).
make_repo
: > "$work/log"
env STUB_LOG="$work/log" STORE="$store" PERCOLATOR_RELEASE_ROOT="$repo" SPARKLE_BIN="$sparkle" XCODEBUILD="$bin/xcodebuild" \
  CODESIGN="$bin/codesign" XCRUN="$bin/xcrun" HDIUTIL="$bin/hdiutil" SPCTL="$bin/spctl" SECURITY="$bin/security" \
  CURL="$bin/curl" GH="$bin/gh" DSYMS="$bin/dsyms" PERCOLATOR_RELEASE_SLEEP="$bin/sleep" WEBSITE="$bin/website" \
  PERCOLATOR_RELEASE_REPO=owner/app STUB_NOTARY_DELAY=4 PERCOLATOR_RELEASE_HEARTBEAT=0.2 \
  "$script" mac --version 26.2 --dry-run > "$work/out" 2>&1 < /dev/null &
killed=$!
for ((i = 0; i < 100; i++)); do grep -q 'notarize.app progress' "$work/out" && break; /bin/sleep 0.1; done
kill -9 "$killed"; wait "$killed" 2> /dev/null
before=$(grep -c 'progress elapsed=' "$work/out"); /bin/sleep 0.8; after=$(grep -c 'progress elapsed=' "$work/out")
((before > 0 && after - before <= 1)); check "a killed release's heartbeat stops ticking" $?
make_repo
run -- mac --version 26.2
((status == 0)) && ! grep -q 'progress elapsed=' "$work/out"; check "a quick command prints no heartbeat" $?

make_repo
run STUB_CI=none -- mac --version 26.2 --preflight-only
((status == 0)) && ! grep -q '^gh workflow run' "$work/log" && grep -q -x '::phase preflight done' "$work/out" &&
  no_archive && no_push && no_github && rolled_back && [[ -z "$(git_ status --porcelain)" ]]
check "--preflight-only runs every gate, no CI, then stops before the notes and the commit" $?
make_repo
fragment 1 "NEW mac: A thing. (#1)"
run -- mac --version 26.2 --preflight-only
((status == 0)) && [[ -z "$(git_ status --porcelain)" ]] && [[ -f "$repo/release-notes/next/1.txt" ]]
check "--preflight-only compiles no notes" $?
make_repo
git_ tag -a mac/26.2 -m x
run -- mac --version 26.2 --preflight-only
((status == 0)) && no_push && no_github && grep -q 'mac/26.2 is tagged' "$work/out" && ! grep -q '^xcodebuild' "$work/log"
check "--preflight-only on a tagged version resumes nothing" $?
make_repo
refuses "--preflight-only with --dry-run" -- mac --version 26.2 --preflight-only --dry-run

status_of() { grep "^::state $1 " "$work/out"; } # status_of <app>: its ::state line
read_only() { [[ "$(git_ rev-parse HEAD)" == "$base" && -z "$(git_ status --porcelain --untracked-files=no)" ]] &&
  ! grep -q -e '^gh release' -e '^gh api -X' -e '^gh workflow' -e '^xcodebuild' "$work/log"; }
make_repo
fragment 1 "NEW mac: A thing. (#1)"
run PERCOLATOR_RELEASE_YEAR=26 -- all --status
((status == 0)) && [[ "$(status_of mac)" == "::state mac 26.1 pending 1 fragment" ]] &&
  [[ "$(status_of ios)" == "::state ios - nothing" ]] && read_only
check "--status: pending fragments give the next version; an app with none has nothing" $?
make_repo
notes_file 26.4
run -- mac --status
((status == 0)) && [[ "$(status_of mac)" == "::state mac 26.4 notes-waiting release-notes/mac/26.4.md" ]] &&
  [[ -z "$(status_of ios)" ]] && read_only
check "--status: compiled notes waiting for the OK" $?
make_repo
git_ tag -a mac/26.2 -m x
run -- mac --status
[[ "$(status_of mac)" == "::state mac 26.2 tagged" ]]; check "--status: a tag without a verified build" $?
mkdir -p "$repo/build/release/26.2"; git_ rev-parse HEAD > "$repo/build/release/26.2/built"
run -- mac --status
[[ "$(status_of mac)" == "::state mac 26.2 tagged" ]]; check "--status: a built stamp without the verified assets is tagged" $?
touch "$repo/build/release/26.2/assets.sha256"
run -- mac --status
[[ "$(status_of mac)" == "::state mac 26.2 built" ]]; check "--status: a tag built and verified, not pushed" $?
git_ push -q origin mac/26.2
run -- mac --status
[[ "$(status_of mac)" == "::state mac 26.2 pushed" ]]; check "--status: a pushed tag with no GitHub Release" $?
mkdir -p "$store/rel/1/assets"; echo mac/26.2 > "$store/rel/1/tag"; echo true > "$store/rel/1/draft"
run -- mac --status
[[ "$(status_of mac)" == "::state mac 26.2 drafted" ]] && read_only; check "--status: a draft GitHub Release" $?
echo false > "$store/rel/1/draft"
run -- mac --status
[[ "$(status_of mac)" == "::state mac 26.2 released https://github.com/owner/app/releases/tag/mac/26.2" ]]
check "--status: a published release with nothing after it" $?
fragment 2 "FIXED mac: A fix. (#2)"
run PERCOLATOR_RELEASE_YEAR=26 -- mac --status
[[ "$(status_of mac)" == "::state mac 26.3 pending 1 fragment" ]]; check "--status: notes pending after a release" $?
run STUB_LIST_FAIL=1 -- mac --status
((status != 0)) && grep -q "can't list the releases" "$work/out"; check "--status: unreadable releases fail, never guess" $?
fragment 3 "BOGUS mac: Not a type. (#3)"
run -- mac --status
((status != 0)) && [[ -z "$(status_of mac)" ]]; check "--status: a malformed fragment fails, never a wrong count" $?

# Level with origin/main, clean tree
make_repo
echo more > "$repo/README.md"; git_ add README.md; git_ commit -q -m ahead
run -- mac --version 26.2
((status != 0)) && no_archive && no_github && no_tag; check "refuses a HEAD ahead of origin/main before building" $?
grep -q "isn't origin/main" "$work/out"; check "the not-level refusal says why" $?
make_repo
echo dirty > "$repo/untracked.txt"
refuses "a dirty tree" -- mac --version 26.2
grep -q -i 'clean' "$work/out" && grep -q 'untracked.txt' "$work/out"; check "the dirty-tree refusal says why" $?
rm "$repo/untracked.txt"
echo more >> "$repo/release-notes/mac/26.2.md"
refuses "uncommitted edits to committed (frozen) notes" -- mac --version 26.2
git_ checkout -q -- release-notes

# Notes: compiled by the run, then the person's OK (exit 3 without a terminal; --notes-approved on the next run)
make_repo
git_ rm -q release-notes/mac/26.2.md; fragment a "NEW: Fresh thing. (#300)"; fragment b "INTERNAL mac: Plumbing. (#301)"
fragment c "NEW ios: iOS only. (#302)"
run -- mac --version 26.2
((status == 3)) && no_archive && no_push && no_github && no_tag && [[ "$(git_ rev-parse HEAD)" == "$base" ]] &&
  [[ -f "$repo/release-notes/mac/26.2.md" && ! -e "$repo/release-notes/next/b.txt" ]] &&
  [[ "$(cat "$repo/release-notes/next/a.txt")" == "NEW ios: Fresh thing. (#300)" ]]
check "a run without a terminal compiles the notes and stops (exit 3) for the person's OK" $?
grep -q -- '- Fresh thing.' "$work/out" && grep -q 'release.sh mac --version 26.2 --notes-approved' "$work/out"
check "it shows the public notes and the command that approves them" $?
run -- mac --version 26.2
((status == 3)) && no_archive; check "a re-run without the approval stops again" $?
sed -i '' 's/^- Fresh thing\. (#300)$/&\
- Edited by the person. (#303)/' "$repo/release-notes/mac/26.2.md"
run -- mac --version 26.2 --notes-approved
((status == 0)) && [[ -n "$(git -C "$origin" tag --list mac/26.2)" ]]; check "--notes-approved releases the waiting notes" $?
git_ show --stat HEAD | grep -q 'release-notes/mac/26.2.md' && git_ show HEAD:release-notes/mac/26.2.md | grep -q 'Edited by the person' &&
  ! git_ cat-file -e HEAD:release-notes/next/b.txt 2> /dev/null && git_ cat-file -e HEAD:release-notes/next/c.txt &&
  [[ "$(git_ show HEAD:release-notes/next/a.txt)" == "NEW ios: Fresh thing. (#300)" ]]
check "the release commit freezes the edited notes and consumes the mac fragments" $?
grep -q 'Edited by the person' "$(rel)/notes"; check "the release's notes include the edit" $?
make_repo
refuses "--notes-approved with no notes waiting" -- mac --version 26.2 --notes-approved
grep -q "isn't waiting" "$work/out"; check "the approval refusal says why" $?
make_repo
git_ rm -q release-notes/mac/26.2.md; fragment a "NEW: Fresh thing. (#300)"
run -- mac --version 26.2
echo dirty > "$repo/untracked.txt"
refuses "waiting notes beside another change" -- mac --version 26.2 --notes-approved
rm "$repo/untracked.txt"
printf 'NEW ios: Sneaked in. (#999)\n' > "$repo/release-notes/next/999.txt"
refuses "waiting notes beside a new fragment" -- mac --version 26.2 --notes-approved
grep -q 'release-notes/next/999.txt' "$work/out"; check "the new fragment is named" $?
rm "$repo/release-notes/next/999.txt"
echo watch >> "$repo/release-notes/platforms"
refuses "waiting notes beside an edited platform list" -- mac --version 26.2 --notes-approved
git_ checkout -q -- release-notes/platforms
run STUB_NOTARY_FAIL=.zip -- mac --version 26.2 --notes-approved
((status != 0)) && no_github && no_tag && landed_untagged mac && git_ cat-file -e HEAD:release-notes/mac/26.2.md
check "a failed build leaves the approved notes in the landed release commit, untagged" $?
run -- mac --version 26.2 --notes-approved
check "... and the next approved run releases" $((status == 0 ? 0 : 1))
make_repo
refuses "a release with no notes at all" -- mac --version 26.4
grep -q "can't compile the release notes" "$work/out"; check "the no-notes refusal names compile.sh" $?

# Notes review with a terminal (script(1) gives release.sh a pty); skipped where script isn't available
cat > "$work/tty-run" << SH
#!/usr/bin/env bash
export STUB_LOG="$work/log" STORE="$store" PERCOLATOR_RELEASE_ROOT="$repo" SPARKLE_BIN="$sparkle" \\
  XCODEBUILD="$bin/xcodebuild" CODESIGN="$bin/codesign" XCRUN="$bin/xcrun" HDIUTIL="$bin/hdiutil" SPCTL="$bin/spctl" \\
  SECURITY="$bin/security" CURL="$bin/curl" GH="$bin/gh" DSYMS="$bin/dsyms" PERCOLATOR_RELEASE_SLEEP="$bin/sleep" \\
  WEBSITE="$bin/website" PERCOLATOR_RELEASE_REPO=owner/app
exec "$script" mac --version 26.2
SH
chmod +x "$work/tty-run"
tty_run() { # tty_run <answer>: a release whose stdin is a terminal answering the notes question
  : > "$work/log"; : > "$work/out"
  base=$(git_ rev-parse HEAD)
  { for ((i = 0; i < 150; i++)); do grep -q 'type ok' "$work/out" 2> /dev/null && break; sleep 0.2; done
    printf '%s\n' "$1"; sleep 1; } | script -q /dev/null "$work/tty-run" > "$work/out" 2>&1
  status=$?
}
if command -v script > /dev/null && printf 'y\n' | script -q /dev/null bash -c '[[ -t 0 ]]' > /dev/null 2>&1; then
  make_repo
  git_ rm -q release-notes/mac/26.2.md; fragment a "NEW: Fresh thing. (#300)"
  tty_run no
  ((status == 3)) && no_archive && [[ -f "$repo/release-notes/mac/26.2.md" ]]; check "answering anything but ok stops, notes kept" $?
  tty_run ok
  ((status == 0)) && [[ -n "$(git -C "$origin" tag --list mac/26.2)" ]]; check "answering ok releases" $?
  grep -q '^website deploy' "$work/log"; check "the terminal run deploys the stub website, never the real one" $?
else
  echo "skip tty notes tests: no pty from script(1)"
fi

# Protocol window (ADR 0036)
make_repo
proto 163 current; commit_all "symbolic floor"
refuses "a floor that isn't frozen (minimumPeer = current)" -- mac --version 26.2
grep -q 'first public release freezes the floor' "$work/out"; check "the unfrozen-floor refusal says how to freeze it" $?
make_repo
proto 170 165; commit_all "floor"
git_ tag ios/26.1 HEAD~1 # speaks 163
refuses "a floor above the newest iOS release's protocol" -- mac --version 26.2
grep -q "above ios/26.1's protocol 163" "$work/out"; check "the iOS-floor refusal names the release" $?
git_ rm -q release-notes/mac/26.2.md; fragment a "NEW: Fresh thing. (#300)"
PERCOLATOR_RELEASE_ROOT="$repo" "$here/../release-notes/compile.sh" mac 26.2 > /dev/null # (the floor refuses before a run compiles)
refuses "a floor above the iOS release's protocol on the approved run too" -- mac --version 26.2 --notes-approved
grep -q "above ios/26.1's protocol 163" "$work/out"; check "waiting notes don't skip the other app's floor check" $?
make_repo
proto 170 160; commit_all "old"; git_ tag mac/26.1 # floor 160
proto 175 165; commit_all "ios"; git_ tag ios/26.1 # speaks 175
proto 180 170; commit_all "raised floor"
known_tags="mac/26.1 "
refuses "a floor raised to a version iOS shipped under 90 days ago" -- mac --version 26.2
grep -q 'rises from 160 (mac/26.1) to 170' "$work/out"; check "the raised-floor refusal says why" $?
run PERCOLATOR_RELEASE_NOW=$(($(date +%s) + 91 * 86400)) -- mac --version 26.2 --dry-run
check "a floor raised to a version iOS shipped 90+ days ago goes ahead" $((status == 0 ? 0 : 1))
proto 180 176; commit_all "floor too high for iOS"
refuses "a raised floor above the newest iOS protocol even when old" PERCOLATOR_RELEASE_NOW=$(($(date +%s) + 91 * 86400)) -- mac --version 26.2
make_repo
proto 160 160; sed -i '' '/minimumPeer/d' "$repo/packages/PercolatorProtocol/Sources/PercolatorProtocol/ProtocolVersion.swift"
commit_all "before the window"; git_ tag mac/26.1
proto 170 165; commit_all "raised past the exact-match 160"
known_tags="mac/26.1 "
refuses "a floor raised past a pre-window release's protocol (no minimumPeer: exact match)" -- mac --version 26.2
grep -q 'rises from 160 (mac/26.1) to 165' "$work/out"; check "a pre-window release's floor is its current" $?
make_repo
proto 170 165; commit_all "floor"
run -- mac --version 26.2 --dry-run
((status == 0)) && grep -q 'Protocol window 165...170' "$work/out"; check "with no iOS release the window is shown and accepted" $?

# TestFlight expiry (#440): a Mac release warns when the newest iOS release is 75+ days old (builds expire after 90)
make_repo
git_ tag ios/26.1 HEAD
run -- mac --version 26.2 --dry-run
((status == 0)) && ! grep -q 'TestFlight' "$work/out"; check "a recent iOS release gives no expiry warning" $?
run PERCOLATOR_RELEASE_NOW=$(($(date +%s) + 76 * 86400)) -- mac --version 26.2 --dry-run
((status == 0)) && grep -q 'warning: the newest iOS release ios/26.1 is 76 days old: its TestFlight build expires in 14 days' "$work/out"
check "a 76-day-old iOS release is warned about, with the days left" $?

# Arguments
make_repo
refuses "no app named" -- --version 26.2
grep -q 'which app' "$work/out"; check "the no-app refusal says how" $?
refuses "an unknown app" -- tv --version 26.2
grep -q "unknown app 'tv' (mac, ios, all)" "$work/out"; check "the unknown-app refusal lists the apps" $?
refuses "the version 1" -- mac --version 1
refuses "the version v1.2" -- mac --version v1.2
refuses "the version 1.2.x" -- mac --version 1.2.x
refuses "the version 1.2.3.4" -- mac --version 1.2.3.4
refuses "a patch 0" -- mac --version 26.2.0
grep -q "YY.N.P" "$work/out"; check "the version refusal says the format" $?
refuses "a positional version" -- mac 26.2
grep -q -e 'unexpected argument' "$work/out"; check "the positional-version refusal says why" $?
refuses "--version without a value" -- mac --version
refuses "the removed --publish option" -- mac --version 26.2 --publish
grep -q 'unknown option --publish' "$work/out"; check "--publish is an unknown option" $?

# Version defaults to the next one from the mac tags, fetched first; a tagged HEAD resumes
make_repo
git_ tag mac/26.1 HEAD~1; git_ push -q origin mac/26.1; git_ tag -d mac/26.1 > /dev/null
run PERCOLATOR_RELEASE_YEAR=26 -- mac --dry-run
((status == 0)) && grep -q 'Releasing Percolator 26.2' "$work/out"; check "the next version counts origin's tags, not only local ones" $?
make_repo
git_ tag mac/26.9 HEAD; git_ tag mac/26.10 HEAD; git_ tag mac/26.10.1 HEAD
known_tags="mac/26.10 mac/26.10.1 mac/26.9 "
run -- mac
grep -q 'Releasing Percolator 26.10.1' "$work/out"; check "HEAD with several mac tags resumes the highest version" $?
make_repo
run PERCOLATOR_RELEASE_YEAR=26 -- mac --dry-run
((status == 0)) && grep -q 'Releasing Percolator 26.1' "$work/out"; check "with no tags the version is YY.1" $?
git_ tag mac/26.1 HEAD~1
echo x > "$repo/x.txt"; commit_all "after 26.1"
known_tags="mac/26.1 "
run PERCOLATOR_RELEASE_YEAR=26 -- mac --dry-run
((status == 0)) && grep -q 'Releasing Percolator 26.2' "$work/out"; check "with mac/26.1 tagged the version is 26.2" $?
git_ tag ios/26.5 HEAD~1
run PERCOLATOR_RELEASE_YEAR=26 -- mac --dry-run
((status == 0)) && grep -q 'Releasing Percolator 26.2' "$work/out"; check "an ios tag doesn't count" $?
run PERCOLATOR_RELEASE_YEAR=27 -- mac --dry-run
((status == 0)) && grep -q 'Releasing Percolator 27.1' "$work/out"; check "a new year starts at YY.1" $?
refuses "a version with neither notes nor fragments" PERCOLATOR_RELEASE_YEAR=26 -- mac --version 26.4
refuses "a malformed release year" PERCOLATOR_RELEASE_YEAR=2x -- mac

# Notes gate
make_repo
fragment b "FIXED mac: Mac only (#301)"
refuses "a pending fragment for mac beside committed notes" -- mac --version 26.2
grep -q 'release-notes/next/b.txt' "$work/out"; check "the pending fragment is named" $?
make_repo
mkdir -p "$repo/release-notes/next"
printf 'garbage\nNEW ios: x\n' > "$repo/release-notes/next/e.txt"; commit_all "malformed"
refuses "a malformed fragment line" -- mac --version 26.2
grep -q 'release-notes/next/e.txt' "$work/out" && grep -q 'malformed' "$work/out"; check "the malformed refusal names the file" $?
make_repo
fragment c "NEW ios: iOS only (#302)"
run -- mac --version 26.2 --dry-run
check "a pending fragment for ios only is allowed" $((status == 0 ? 0 : 1))
run -- mac --version 26.9 --dry-run
f="$repo/build/release/26.9/updates/Percolator-26.9.md"
((status == 0)) && grep -q -e '--embed-release-notes' "$work/log" && [[ "$(head -1 "$f")" == "## Earlier in 26.x" ]] && cmp -s <(history 26.9) "$f"
check "INTERNAL-only notes still embed the year's earlier releases (#1235)" $?
notes_file 28.1 "$(printf '## INTERNAL\n- Rework the sidebar model (#99)')"; commit_all "internal only"
run -- mac --version 28.1 --dry-run
((status == 0)) && ! grep -q -e '--embed-release-notes' "$work/log" && [[ ! -e "$repo/build/release/28.1/updates/Percolator-28.1.md" ]]
check "INTERNAL-only notes with no earlier public release that year embed nothing" $?

# The live appcast: versions and builds never repeat or go back
make_repo
build=$(($(git_ rev-list --count HEAD) + 1))
item() { echo "<item><sparkle:version>$1</sparkle:version><sparkle:shortVersionString>$2</sparkle:shortVersionString></item>"; }
refuses "a version equal to the live appcast's" STUB_APPCAST="<rss><channel>$(item 1 26.2)</channel></rss>" -- mac --version 26.2
grep -q "version 26.2 isn't greater than the live appcast's version 26.2" "$work/out"; check "the equal-version refusal says why" $?
refuses "26.1 against the live 26.10 (numeric, not textual)" STUB_APPCAST="<rss><channel>$(item 1 26.10)</channel></rss>" -- mac --version 26.1
run STUB_APPCAST="<rss><channel>$(item 1 26.1)</channel></rss>" -- mac --version 26.2 --dry-run
check "a greater version than the live one goes ahead" $((status == 0 ? 0 : 1))
refuses "a build equal to the live appcast's" STUB_APPCAST="<rss><channel>$(item "$build" 26.1)</channel></rss>" -- mac --version 26.2
grep -q "build $build isn't greater than the live appcast's build $build" "$work/out"; check "the build refusal says why" $?
refuses "a build in an enclosure attribute" \
  STUB_APPCAST='<rss><channel><item><enclosure sparkle:version="999" sparkle:shortVersionString="26.1"/></item></channel></rss>' -- mac --version 26.2
run STUB_CURL=404 -- mac --version 26.2 --dry-run
((status == 0)) && grep -q 'first release' "$work/out"; check "no live appcast is a first release" $?
refuses "a failed appcast fetch" STUB_CURL=fail -- mac --version 26.2

# Preflight tools and keys
refuses "no Developer ID identity" STUB_IDENTITY=none -- mac --version 26.2
refuses "a Developer ID identity of another team" STUB_IDENTITY=other -- mac --version 26.2
echo key > "$work/AuthKey_TEST.p8"
refuses "a missing notary login" STUB_PROFILE_EXIT=1 -- mac --version 26.2
grep -qF "xcrun notarytool store-credentials percolator-notary --apple-id <apple id> --team-id THP5S299RN --keychain \"$login_keychain\"" "$work/out"
check "the notary refusal prints the command that saves the login" $?
! grep -q '^xcrun notarytool .*--key ' "$work/log"; check "a missing notary login never falls back to the API key" $?
refuses "a missing gh" GH="$work/nowhere" -- mac --version 26.2
run PERCOLATOR_NOTARY_PROFILE=other-profile -- mac --version 26.2 --dry-run
grep -q "^xcrun notarytool history --keychain-profile other-profile --keychain $login_keychain$" "$work/log" &&
  grep -q "^xcrun notarytool submit .*--keychain-profile other-profile --keychain $login_keychain " "$work/log" &&
  ! grep -q '^xcrun notarytool .*--key ' "$work/log"
check "PERCOLATOR_NOTARY_PROFILE picks the login, the API key file unused" $?
run PERCOLATOR_NOTARY_KEYCHAIN="$work/other.keychain-db" -- mac --version 26.2 --dry-run
grep -q "^xcrun notarytool history --keychain-profile percolator-notary --keychain $work/other.keychain-db$" "$work/log"
check "PERCOLATOR_NOTARY_KEYCHAIN picks the keychain file" $?
refuses "a signing key that can't sign (a locked keychain)" STUB_PROBE_FAIL=1 -- mac --version 26.2
grep -q 'login keychain locked' "$work/out"; check "the signing refusal names the locked keychain" $?
run PERCOLATOR_NOTARY_USE_ASC_KEY=1 -- mac --version 26.2 --dry-run
grep -q "^xcrun notarytool history --key $work/AuthKey_TEST.p8 --key-id T9A27CZKM9 --issuer d61f93ca-7007-43de-9376-21d2da4aaa01" "$work/log" &&
  grep -q "^xcrun notarytool submit .*--key $work/AuthKey_TEST.p8 --key-id T9A27CZKM9" "$work/log" &&
  ! grep -q -e '--keychain-profile' "$work/log"
check "PERCOLATOR_NOTARY_USE_ASC_KEY=1 notarizes with the API key" $?
rm "$work/AuthKey_TEST.p8"
printf 'MARKETING_VERSION = 0.1\nMARKETING_VERSION[config=Release] = 0.2\n' > "$repo/apps/mac/Config/Project.xcconfig"; commit_all "two versions"
refuses "a conditional MARKETING_VERSION line" -- mac --version 26.2
grep -q 'exactly one MARKETING_VERSION line' "$work/out"; check "the MARKETING_VERSION refusal says why" $?
make_repo ''
refuses "an empty public key" -- mac --version 26.2
grep -q 'PERCOLATOR_SU_PUBLIC_KEY is empty in apps/mac/Config/Percolator.xcconfig' "$work/out"
check "the empty-key refusal names the xcconfig" $?
make_repo '// generate_keys output goes here'
refuses "a public key value that is only a comment" -- mac --version 26.2
make_repo 'commentedKey= // from generate_keys'
run STUB_KEY=commentedKey= STUB_KEYCHAIN_KEY=commentedKey= -- mac --version 26.2 --dry-run
check "accepts a public key followed by a comment" $((status == 0 ? 0 : 1))
# Base64 may hold `//`, which starts an xcconfig comment: written `/$()/` (apps/mac/AGENTS.md), read back as `//`.
make_repo 'slash/$()/key='
run STUB_KEY=slash//key= STUB_KEYCHAIN_KEY=slash//key= -- mac --version 26.2 --dry-run
check "reads a key whose // is written /\$()/" $((status == 0 ? 0 : 1))
make_repo 'releaseKey=' 'PERCOLATOR_SU_PUBLIC_KEY[config=Release] = otherKey='
refuses "a [config=] public key line" -- mac --version 26.2
grep -q 'exactly one PERCOLATOR_SU_PUBLIC_KEY line' "$work/out"; check "the [config=] refusal says why" $?
make_repo 'releaseKey=' 'PERCOLATOR_SU_PUBLIC_KEY = earlierKey='
refuses "two public key lines" -- mac --version 26.2
make_repo

# Build checks: each failure drops the release commit and tag before anything is pushed
run STUB_NOISY=percolatord -- mac --version 26.2 --dry-run
check "a helper with long codesign -d output passes" $((status == 0 ? 0 : 1))
stops "a helper with get-task-allow in long entitlements" "get-task-allow entitlement" STUB_TASK_ALLOW=percolatord STUB_NOISY=1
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
stops "a missing panels helper" "percolator-panels is missing from the app" STUB_NO_PANELS=1
stops "missing bundled panels" "the bundled panels are missing from the app" STUB_NO_BUNDLED_PANELS=1
stops "a missing issue link helper" "percolator-issue-link is missing from the app" STUB_NO_ISSUE_LINK=1
stops "a missing browser extension" "the browser extension is missing from the app" STUB_NO_BROWSER_EXTENSION=1
stops "a missing Safari extension" "PercolatorSafari.appex is missing from the app" STUB_NO_SAFARI=1
stops "a Safari extension without its scripts" "the Safari extension has no scripts" STUB_NO_SAFARI_SCRIPTS=1
stops "a Safari extension without the hardened runtime" "PercolatorSafari.appex is not signed with the hardened runtime" STUB_NO_RUNTIME=PercolatorSafari.appex
stops "a Safari extension without the sandbox" "PercolatorSafari.appex lacks the com.apple.security.app-sandbox entitlement" \
  STUB_DROP_ENTITLEMENT=PercolatorSafari.appex:com.apple.security.app-sandbox
stops "an app signed without the app group" "Percolator.app isn't signed for the app group" STUB_NO_GROUP=Percolator.app
stops "a Safari extension of another app group" "PercolatorSafari.appex isn't signed for the app group" STUB_SAFARI_GROUP=THP5S299RN.percolator-dev
stops "a helper with get-task-allow" "get-task-allow entitlement" STUB_TASK_ALLOW=percolatord
stops "a menu bar helper without the hardened runtime" "Percolator Menu.app is not signed with the hardened runtime" "STUB_NO_RUNTIME=Percolator Menu.app"
stops "a menu bar helper with a bad signature" "verify failed for Percolator Menu.app" "STUB_VERIFY_FAIL=Percolator Menu.app"
stops "a menu bar helper with get-task-allow" "Percolator Menu.app has the get-task-allow entitlement" "STUB_TASK_ALLOW=Percolator Menu.app"
stops "a missing menu bar helper" "Percolator Menu.app is missing from the app" STUB_NO_MENUBAR=1
stops "an app that doesn't state get-task-allow false" "Percolator.app doesn't state get-task-allow false" STUB_NO_TASK_DENY=Percolator.app
stops "a menu bar helper that doesn't state get-task-allow false" "Percolator Menu.app doesn't state get-task-allow false" \
  "STUB_NO_TASK_DENY=Percolator Menu.app"
# Xcode's Developer ID signing drops a stated get-task-allow false: the export's app and menu bar helper are re-signed
# with their own entitlements file (helper first, the app's seal covers it), hardened and timestamped, before every check.
make_repo
run -- mac --version 26.2 --dry-run
resign() { echo "^codesign --force --options runtime --timestamp --entitlements $repo/apps/mac/$1.entitlements --sign FEDCBA9876543210FEDCBA9876543210FEDCBA98"; }
((status == 0)) && in_order '^xcodebuild -exportArchive' "$(resign Release) .*/Contents/Helpers/Percolator Menu.app\$" \
  "$(resign App) .*/export/Percolator.app\$" '^codesign --verify'
check "the export's menu bar helper, then its app, are re-signed with their entitlements before the checks" $?
stops "a failed re-sign of the app" "can't re-sign Percolator.app" STUB_RESIGN_FAIL=Percolator.app
stops "a failed re-sign of the menu bar helper" "can't re-sign Percolator Menu.app" "STUB_RESIGN_FAIL=Percolator Menu.app"
make_repo
git_ rm -q apps/mac/Release.entitlements; commit_all "no entitlements"
stops "a missing Release.entitlements" "no apps/mac/Release.entitlements"
make_repo
git_ rm -q apps/mac/App.entitlements; commit_all "no app entitlements"
stops "a missing App.entitlements" "no apps/mac/App.entitlements"
make_repo

# The EdDSA key (#1191): exported by generate_keys (trusted by the Keychain item: no prompt) into a private folder,
# handed to generate_appcast as a file (its own Keychain read would prompt), removed right after and on every exit.
exported_key() { sed -n 's/^generate_keys -x //p' "$work/log" | head -1; }
run -- mac --version 26.2 --dry-run
key=$(exported_key)
((status == 0)) && [[ -n "$key" ]] && in_order '^generate_keys -x ' "^appcast-key-read $key\$" &&
  grep -q '^export-dir-mode 700$' "$work/log" && [[ ! -e "$key" && ! -e "$(dirname "$key")" ]]
check "generate_appcast signs with the key generate_keys exported into a private folder, removed afterwards" $?
grep -q '^generate_appcast .*--ed-key-file ' "$work/log" && ! grep -q 'testPrivateKey=' "$work/out"
check "the private key never reaches the output" $?
stops "a key that can't be exported" "can't export the EdDSA key" STUB_EXPORT_FAIL=1
run STUB_APPCAST_FAIL=1 -- mac --version 26.2
key=$(exported_key)
((status != 0)) && [[ -n "$key" && ! -e "$(dirname "$key")" ]] && landed_untagged mac
check "a failed generate_appcast still removes the exported key" $?
make_repo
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
run -- mac --version 26.2 --dry-run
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
run STUB_EXTRA_BROWSER_HELPER=1 -- mac --version 26.2 --dry-run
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
run STUB_STAPLE_FAIL=2 -- mac --version 26.2 --dry-run
((status == 0)) && [[ $(grep -c '^xcrun stapler staple .*\.app$' "$work/log") == 3 && $(grep -c '^sleep 30$' "$work/log") == 2 ]] &&
  grep -q '^::phase notarize.app progress no ticket to staple yet (2/11)' "$work/out"
check "a ticket not there yet is tried again" $?
stops "a ticket that never comes" "can't staple Apple's ticket to Percolator.app" STUB_STAPLE_FAIL=99
[[ $(grep -c '^xcrun stapler staple' "$work/log") == 11 ]] && ! grep -q '^hdiutil create' "$work/log"
check "stapling gives up after 11 tries, before the DMG" $?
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

# iOS (#440): the same preflight, notes and rollback; archive + export (app-store-connect) of the tagged commit before
# the push; after it the upload, What to Test, the external group, Beta App Review and a GitHub Release not marked latest.
echo key > "$work/AuthKey_TEST.p8"
ios_tags() { git_ tag --list 'ios/*' | tr '\n' ' '; }
ios_rolled_back() {
  [[ "$(git_ rev-parse HEAD)" == "$base" && -z "$(git_ status --porcelain)" && -z "$(ios_tags)" ]] &&
    grep -q '^MARKETING_VERSION = 0.1$' "$repo/apps/ios/Config/Project.xcconfig"
}
ios_not_pushed() { [[ "$(git -C "$origin" rev-parse main)" == "$base" && -z "$(git -C "$origin" tag --list 'ios/*')" ]]; }
no_testflight() { [[ "$(uploads)" == 0 ]] && ! grep -q -e '^asc .*builds add-groups' -e '^asc .*test-notes \(create\|update\)' -e '^asc .*review submit' "$work/log"; }
uploads() { grep -c '^xcodebuild -exportArchive.*ios-26.2/upload' "$work/log"; }
ios_refuses() { # ios_refuses <description> [env...] -- <args>
  local description=$1; shift
  run "$@"
  ((status != 0)) && ! grep -q '^xcodebuild archive' "$work/log" && ios_not_pushed && no_github && [[ -z "$(ios_tags)" ]]
  check "refuses $description before building (iOS)" $?
}
ios_stops() { # ios_stops <description> <expected error pattern> [env...]: fails after its commit landed, untagged
  local description=$1 reason=$2; shift 2
  run "$@" -- ios --version 26.2
  ((status != 0)) && no_github && [[ -z "$(ios_tags)" ]] && landed_untagged ios && ! grep -q 'ios-26.2/upload' "$work/log" &&
    grep -q -e "$reason" "$work/out"
  check "$description stops the release, its commit on main without a tag (iOS)" $?
}
ios_public() { PERCOLATOR_RELEASE_ROOT="$repo" "$here/../release-notes/read.sh" ios "$1"; }

# The Mac's delta sources are the Mac's alone (#1191: an iOS release pruned the cache, its version below every zip's)
make_repo
mkdir -p "$repo/build/release/archives"; echo zip > "$repo/build/release/archives/Percolator-26.1.zip"
run -- ios --version 26.2 --dry-run
((status == 0)) && [[ -f "$repo/build/release/archives/Percolator-26.1.zip" ]] && ! grep -q 'delta sources' "$work/out" &&
  ! grep -q '^gh api repos/owner/app/releases' "$work/log"
check "an iOS release neither lists the Mac's releases for deltas nor prunes their cached zips" $?

# Dry run
make_repo
build=$(($(git_ rev-list --count HEAD) + 1))
dist="$repo/build/release/ios-26.2"
run -- ios --version 26.2 --dry-run
check "an iOS dry run exits 0" $((status == 0 ? 0 : 1))
grep -q 'Releasing Percolator 26.2 for iOS' "$work/out"; check "the iOS version is announced" $?
in_order '^gh run list' '^asc .*builds list' '^xcodebuild archive' '^xcodebuild -exportArchive'
check "CI and TestFlight are read, then archive and export" $?
grep -q "^xcodebuild archive -project $repo/apps/ios/PercolatorCompanion.xcodeproj -scheme PercolatorCompanion -configuration Release -destination generic/platform=iOS " "$work/log"
check "the archive is the iOS app's Release scheme for devices" $?
grep -q "^xcodebuild archive.* -allowProvisioningUpdates -authenticationKeyPath $work/AuthKey_TEST.p8 -authenticationKeyID T9A27CZKM9 -authenticationKeyIssuerID d61f93ca-7007-43de-9376-21d2da4aaa01 " "$work/log" &&
  grep -q "^xcodebuild -exportArchive.* -allowProvisioningUpdates -authenticationKeyPath $work/AuthKey_TEST.p8 -authenticationKeyID T9A27CZKM9" "$work/log"
check "archive and export sign with the App Store Connect API key" $?
grep -q "^xcodebuild archive.* CURRENT_PROJECT_VERSION=$build\( \|$\)" "$work/log"; check "the iOS build number is the release commit's commit count" $?
grep -q "^xcodebuild archive -project $repo/apps/ios/.* -disableAutomaticPackageResolution " "$work/log"
check "the iOS archive builds the committed Package.resolved, never re-resolving" $?
grep -q '<string>app-store-connect</string>' "$dist/ExportOptions.plist" && grep -q '<string>export</string>' "$dist/ExportOptions.plist" &&
  grep -q 'THP5S299RN' "$dist/ExportOptions.plist"
check "the local export is app-store-connect, to a file, for the team" $?
ios_not_pushed && no_github && ios_rolled_back && no_testflight; check "an iOS dry run pushes, uploads and submits nothing, and leaves no commit or tag" $?
grep -q 'dry run: dropped the release commit and ios/26.2' "$work/out"; check "an iOS dry run says it dropped them" $?
[[ ! -e "$dist/built" ]]; check "an iOS dry run's build can't be uploaded (no built mark)" $?
grep -q 'Answer approvals from the notification' "$work/out" && ! grep -q 'Push plumbing' "$work/out"
check "the iOS public notes are shown, INTERNAL left out" $?

# A release
make_repo
build=$(($(git_ rev-list --count HEAD) + 1))
run -- ios --version 26.2
check "an iOS release exits 0" $((status == 0 ? 0 : 1))
grep -q -x '::phase testflight.processing start' "$work/out" &&
  grep -q -x '::phase release done https://github.com/owner/app/releases/tag/ios/26.2' "$work/out"
check "an iOS release prints its TestFlight phases and a release done line" $?
commit=$(git_ rev-parse HEAD)
[[ "$(git_ rev-parse HEAD^)" == "$base" && "$(git -C "$origin" rev-parse main)" == "$commit" &&
  "$(git -C "$origin" rev-parse 'ios/26.2^{commit}')" == "$commit" ]]
check "one iOS release commit on main, tagged ios/26.2, pushed" $?
[[ "$(git_ log -1 --format=%s)" == "chore: release Percolator 26.2 for iOS" ]]; check "the iOS release commit names the release" $?
git_ show HEAD:apps/ios/Config/Project.xcconfig | grep -q '^MARKETING_VERSION = 26.2$' &&
  git_ show HEAD:apps/mac/Config/Project.xcconfig | grep -q '^MARKETING_VERSION = 0.1$'
check "the release commit sets the iOS MARKETING_VERSION only" $?
in_order '^xcodebuild archive' '^xcodebuild -exportArchive.*ios-26.2/export' '^xcodebuild -exportArchive.*ios-26.2/upload' \
  "^asc .*builds wait --app 6833256273 --build-number $build --platform IOS" '^asc .*test-notes create' \
  '^asc .*builds add-groups --build-id b[0-9]* --group Public' '^asc .*testflight review submit --build-id b[0-9]* --confirm' \
  '^gh release create ios/26.2 '
check "archive, export, then upload, processing, What to Test, the external group, review, GitHub Release" $?
grep -q '<string>upload</string>' "$repo/build/release/ios-26.2/UploadOptions.plist"; check "the upload exports to App Store Connect" $?
[[ "$(cat "$store/asc/notes")" == "$(printf 'New\n- Answer approvals from the notification')" ]]
check "What to Test is the public iOS notes as plain text (section names, no Markdown headings)" $?
! grep -q '^asc --profile' "$work/log" && grep -q "^asc-env key=T9A27CZKM9 issuer=d61f93ca-7007-43de-9376-21d2da4aaa01 path=$work/AuthKey_TEST.p8 profile= bypass=0$" "$work/log"
check "asc authenticates with the API key file, never the keychain profile (#1447)" $?
grep -q '^gh release create ios/26.2 .*--latest=false' "$work/log" && grep -q '^gh release create ios/26.2 .*--verify-tag' "$work/log"
check "the iOS GitHub Release is never marked latest (the Mac's feed)" $?
[[ "$(cat "$(rel)/draft")" == false ]] && [[ "$(cat "$(rel)/notes")" == "$(ios_public 26.2)" ]]
check "the iOS GitHub Release is published with the public notes" $?
[[ ! -s "$store/latest" ]]; check "the latest release is untouched" $?
! grep -q '^website' "$work/log"; check "an iOS release doesn't deploy the website (its page shows the Mac notes)" $?
grep -q "^Released Percolator 26.2 ($build) for iOS: in TestFlight group Public, waiting for Beta App Review" "$work/out"
check "the result names the TestFlight group and the review" $?
run -- ios --version 26.2
((status == 0)) && grep -q 'already released' "$work/out" && [[ "$(uploads)" == 0 ]] && [[ "$(releases)" == 1 ]]
check "a re-run of a finished iOS release does nothing" $?

# Upload: retried; Apple refusing a build number it already has counts as done; a failure re-runs cleanly
make_repo
run STUB_IOS_UPLOAD_FAIL="2 The network connection was lost." -- ios --version 26.2
((status == 0)) && [[ "$(uploads)" == 3 ]] && grep -q '^sleep ' "$work/log"; check "a failing upload is retried with waits" $?
make_repo
run STUB_IOS_UPLOAD_FAIL="1 Redundant Binary Upload. You've already uploaded a build with build number '9' for version number '26.2'." -- ios --version 26.2
((status == 0)) && [[ "$(uploads)" == 1 ]] && grep -q 'already has build' "$work/out"
check "App Store Connect already having the build counts as uploaded" $?
duplicate="error: exportArchive The provided entity includes an attribute with a value that has already been used. The bundle version must be higher than the previously uploaded version:"
make_repo
build=$(($(git_ rev-list --count HEAD) + 1))
run STUB_IOS_UPLOAD_FAIL="1 $duplicate ‘${build}’. (ID: 88a2b57d)" -- ios --version 26.2
((status == 0)) && [[ "$(uploads)" == 1 ]] && grep -q 'already has build' "$work/out"
check "the 'value already used' answer for this build counts as uploaded (#1447)" $?
make_repo
run STUB_IOS_UPLOAD_FAIL="9 $duplicate ‘99999’. (ID: 88a2b57d)" PERCOLATOR_RELEASE_ATTEMPTS=1 -- ios --version 26.2
((status != 0)) && ! grep -q 'already has build' "$work/out" && [[ "$(releases)" == 0 ]]
check "the same answer naming another build still fails" $?
make_repo
run STUB_ASC_VIEW_EMPTY=1 -- ios --version 26.2
((status == 0)) && grep -q '^asc .*review submit' "$work/log" && [[ "$(releases)" == 1 ]]
check "no submission, told with exit 0 and a notice on stderr, is submitted (#1447)" $?
make_repo
run PERCOLATOR_ASC_PROFILE=other -- ios --version 26.2
((status == 0)) && grep -q '^asc --profile other ' "$work/log" && ! grep -q '^asc-env key=T9A27CZKM9' "$work/log"
check "PERCOLATOR_ASC_PROFILE still picks a stored asc profile" $?
make_repo
run STUB_IOS_UPLOAD_FAIL="9 The network connection was lost." PERCOLATOR_RELEASE_ATTEMPTS=2 -- ios --version 26.2
((status != 0)) && [[ -n "$(git -C "$origin" tag --list 'ios/26.2')" ]] && grep -q 're-run' "$work/out" && [[ "$(releases)" == 0 ]]
check "an upload that keeps failing stops after the push, saying to re-run" $?
run -- ios
((status == 0)) && ! grep -q '^xcodebuild archive' "$work/log" && [[ "$(uploads)" == 1 ]] && [[ "$(releases)" == 1 ]] &&
  grep -q 'Releasing Percolator 26.2 for iOS' "$work/out"
check "a re-run on the tagged HEAD uploads the verified archive and finishes, never rebuilding" $?

# TestFlight steps are re-runnable: a failed review submission resumes without repeating the rest
make_repo
run STUB_ASC_SUBMIT_FAIL=1 -- ios --version 26.2
((status != 0)) && [[ "$(releases)" == 0 ]]; check "a failed Beta App Review submission stops before the GitHub Release" $?
run -- ios --version 26.2
((status == 0)) && [[ "$(uploads)" == 1 ]] && grep -q '^asc .*test-notes update' "$work/log" &&
  ! grep -q '^asc .*test-notes create' "$work/log" && ! grep -q '^asc .*add-groups' "$work/log" &&
  grep -q '^asc .*review submit' "$work/log" && [[ "$(grep -c . "$store/asc/groups")" == 1 ]] && [[ "$(releases)" == 1 ]]
check "the re-run updates What to Test, keeps the group, submits and publishes" $?
make_repo
run STUB_ASC_VIEW_BROKEN=1 -- ios --version 26.2
((status != 0)) && ! grep -q '^asc .*review submit' "$work/log" && grep -q 'Beta App Review submission' "$work/out"
check "an unreadable review submission stops without submitting again" $?
make_repo
long=$(for ((i = 0; i < 120; i++)); do echo "- A long line about change number $i in this release (#$i)"; done)
printf '## NEW\n%s\n\n## FIXED\n- A fix (#2)\n' "$long" > "$repo/release-notes/ios/26.2.md"; commit_all "long notes"
run -- ios --version 26.2
((status == 0)) && (($(wc -c < "$store/asc/notes") <= 4001)) && ! grep -q '^##' "$store/asc/notes" && grep -q '…$' "$store/asc/notes"
check "What to Test is cut to App Store Connect's 4000 characters, marked" $?
make_repo
run STUB_IOS_UPLOAD_FAIL="9 lost" PERCOLATOR_RELEASE_ATTEMPTS=1 -- ios --version 26.2
echo changed > "$repo/build/release/ios-26.2/PercolatorCompanion.xcarchive/extra"
run -- ios --version 26.2
((status != 0)) && grep -q "isn't the archive the build verified" "$work/out" && [[ "$(uploads)" == 0 ]]
check "a changed archive is never uploaded on a re-run" $?
make_repo
run STUB_IOS_UPLOAD_FAIL="9 lost" PERCOLATOR_RELEASE_ATTEMPTS=1 -- ios --version 26.2
/usr/libexec/PlistBuddy -c 'Add :Tampered string yes' "$repo/build/release/ios-26.2/PercolatorCompanion.xcarchive/Info.plist"
run -- ios --version 26.2
((status != 0)) && grep -q "isn't the archive the build verified" "$work/out" && [[ "$(uploads)" == 0 ]]
check "a change to the archive's Info.plist beyond Xcode's upload record is refused too" $?
make_repo
run STUB_ASC_PROCESSING_FAIL=1 -- ios --version 26.2
((status != 0)) && grep -q 'processing' "$work/out" && ! grep -q '^asc .*add-groups' "$work/log"
check "a build App Store Connect can't process stops before the group and review" $?

# Build failures before the push roll back
make_repo
ios_stops "a failed iOS archive" "archive failed" STUB_IOS_ARCHIVE_FAIL=1
ios_stops "a failed iOS export" "export failed" STUB_IOS_EXPORT_FAIL=1
ios_stops "an archive with another build number" "CFBundleVersion is '7'" STUB_BUILD=7
ios_stops "an archive with another version" "CFBundleShortVersionString is '9.9'" STUB_VERSION=9.9

# Resume never rebuilds
make_repo
git_ tag ios/26.2
run -- ios --version 26.2
((status != 0)) && grep -q 'no verified build' "$work/out" && ! grep -q '^xcodebuild' "$work/log"
check "an iOS tag without a verified build is refused" $?

# Preflight
make_repo
ios_refuses "an iOS version without notes or fragments" -- ios --version 26.3
make_repo
git_ tag ios/26.5 HEAD~1
ios_refuses_tagged() { run "$@"; ((status != 0)) && ! grep -q '^xcodebuild archive' "$work/log" && ios_not_pushed; }
ios_refuses_tagged -- ios --version 26.2; check "refuses an iOS version not above the released ios/26.5" $?
grep -q "isn't greater than the released ios/26.5" "$work/out"; check "the iOS version refusal names the tag" $?
make_repo
git_ tag mac/26.5 HEAD
run -- ios --version 26.2 --dry-run
check "a mac tag doesn't count for iOS versions" $((status == 0 ? 0 : 1))
make_repo
ios_refuses "a build number TestFlight already passed" STUB_ASC_BUILDS="99999:2026-12-01T01:42:50-08:00" -- ios --version 26.2
grep -q "isn't greater than TestFlight's build 99999" "$work/out"; check "the build-number refusal names TestFlight's build" $?
ios_refuses "no external TestFlight group" STUB_ASC_NO_GROUP=1 -- ios --version 26.2
grep -q "no external TestFlight group 'Public'" "$work/out"; check "the group refusal names the group" $?
ios_refuses "unset Beta App Review contact details" STUB_ASC_NO_CONTACT=1 -- ios --version 26.2
grep -q 'Beta App Review contact' "$work/out"; check "the contact refusal says what's missing" $?
ios_refuses "unset TestFlight Test Information" STUB_ASC_NO_TEST_INFO=1 -- ios --version 26.2
grep -q 'Test Information' "$work/out"; check "the test-information refusal says what's missing" $?
run STUB_ASC_NO_CONTACT=1 STUB_ASC_NO_TEST_INFO=1 -- ios --version 26.2 --dry-run
((status == 0)) && grep -q 'warning: .*Beta App Review contact' "$work/out"; check "a dry run only warns about review details" $?
ios_refuses "asc signed out" STUB_ASC_BROKEN=1 -- ios --version 26.2
ios_refuses "a missing API key file" PERCOLATOR_ASC_KEY_PATH="$work/none.p8" -- ios --version 26.2
grep -q "$work/none.p8" "$work/out"; check "the key refusal names the file" $?
make_repo
sed -i '' '/MARKETING_VERSION/d' "$repo/apps/ios/Config/Project.xcconfig"; commit_all "no version"
ios_refuses "an iOS xcconfig without MARKETING_VERSION" -- ios --version 26.2

# Protocol window against the Mac releases (ADR 0036)
make_repo
proto 170 165; commit_all "floor"
git_ tag mac/26.1 HEAD~1 # speaks 163
ios_refuses_tagged -- ios --version 26.2; check "refuses an iOS floor above the newest Mac release's protocol" $?
grep -q "above mac/26.1's protocol 163" "$work/out"; check "the Mac-floor refusal names the release" $?
make_repo
proto 170 160; commit_all "old"; git_ tag ios/26.1 # floor 160
proto 175 165; commit_all "mac"; git_ tag mac/26.1 # speaks 175
proto 180 170; commit_all "raised floor"
ios_refuses_tagged -- ios --version 26.2; check "refuses an iOS floor raised to a version the Mac shipped under 90 days ago" $?
grep -q 'rises from 160 (ios/26.1) to 170' "$work/out"; check "the raised iOS floor refusal says why" $?
run PERCOLATOR_RELEASE_NOW=$(($(date +%s) + 91 * 86400)) -- ios --version 26.2 --dry-run
check "an iOS floor raised to a version the Mac shipped 90+ days ago goes ahead" $((status == 0 ? 0 : 1))

# Notes: compiled for ios, then the person's OK
make_repo
fragment a "NEW ios: Fresh thing. (#300)"
run -- ios --version 26.3
((status == 3)) && [[ -f "$repo/release-notes/ios/26.3.md" ]] && [[ -z "$(ios_tags)" ]] && grep -q 'ios --version 26.3 --notes-approved' "$work/out"
check "an iOS release without a terminal compiles the ios notes and waits (exit 3)" $?
grep -q -x '::phase notes waiting release-notes/ios/26.3.md' "$work/out"; check "the notes stop prints a notes waiting marker" $?
run -- ios --version 26.3 --notes-approved
((status == 0)) && git_ show HEAD:release-notes/ios/26.3.md | grep -q 'Fresh thing' && [[ "$(cat "$store/asc/notes")" == "- Fresh thing." || "$(cat "$store/asc/notes")" == *"Fresh thing"* ]]
check "--notes-approved freezes the ios notes in the release commit and uses them for What to Test" $?

# Both apps (#1245): `all` compiles both apps' notes and stops once; --notes-approved releases both from one release
# commit tagged mac/<v> and ios/<v> (the Mac first, then iOS tags and builds that same commit).
both_fragments() { fragment a "NEW: Both apps. (#300)"; fragment b "FIXED mac: Mac only. (#301)"; fragment c "NEW ios: iOS only. (#302)"; }
both=(all --version mac=26.4 --version ios=26.3)
mac_archived() { grep -q "^xcodebuild archive -project $repo/apps/mac/" "$work/log"; }
ios_archived() { grep -q "^xcodebuild archive -project $repo/apps/ios/" "$work/log"; }
origin_tag() { git -C "$origin" rev-parse -q --verify "refs/tags/$1^{commit}" 2> /dev/null; }
uploads_of() { grep -c "^xcodebuild -exportArchive.*ios-$1/upload" "$work/log"; }
waiting() { [[ "$(git_ status --porcelain --untracked-files=all -- "release-notes/$1")" == "?? release-notes/$1" ]]; }

make_repo
both_fragments
run -- "${both[@]}"
((status == 3)) && ! mac_archived && ! ios_archived && [[ "$(git_ rev-parse HEAD)" == "$base" ]] &&
  [[ -z "$(git_ tag --list)" ]] && waiting mac/26.4.md && waiting ios/26.3.md &&
  [[ ! -e "$repo/release-notes/next/a.txt" && ! -e "$repo/release-notes/next/b.txt" && ! -e "$repo/release-notes/next/c.txt" ]]
check "all compiles both apps' notes and stops once (exit 3), building nothing" $?
grep -q -- '- Both apps.' "$work/out" && grep -q -- '- Mac only.' "$work/out" && grep -q -- '- iOS only.' "$work/out" &&
  grep -q 'release-notes/mac/26.4.md' "$work/out" && grep -q 'release-notes/ios/26.3.md' "$work/out" &&
  grep -q 'scripts/release.sh all --version mac=26.4 --version ios=26.3 --notes-approved' "$work/out" &&
  ! grep -q -e 'release.sh mac --version' -e 'release.sh ios --version' "$work/out"
check "it shows both apps' notes and the one command that approves both" $?
grep -q -x '::phase notes waiting release-notes/mac/26.4.md' "$work/out" &&
  grep -q -x '::phase notes waiting release-notes/ios/26.3.md' "$work/out"
check "all's one stop marks both notes files waiting" $?
build=$(($(git_ rev-list --count HEAD) + 1))
run -- "${both[@]}" --notes-approved
check "all --notes-approved exits 0" $((status == 0 ? 0 : 1))
commit=$(git_ rev-parse HEAD)
[[ "$(git_ rev-parse HEAD^)" == "$base" && "$(git -C "$origin" rev-parse main)" == "$commit" &&
  "$(origin_tag mac/26.4)" == "$commit" && "$(origin_tag ios/26.3)" == "$commit" ]]
check "one release commit for both apps, tagged mac/26.4 and ios/26.3, pushed" $?
[[ "$(git_ log -1 --format=%s)" == "chore: release Percolator 26.4 for Mac and 26.3 for iOS" ]]
check "the release commit names both releases" $?
git_ show HEAD:apps/mac/Config/Project.xcconfig | grep -q '^MARKETING_VERSION = 26.4$' &&
  git_ show HEAD:apps/ios/Config/Project.xcconfig | grep -q '^MARKETING_VERSION = 26.3$' &&
  git_ show HEAD:release-notes/mac/26.4.md | grep -q 'Mac only' && git_ show HEAD:release-notes/ios/26.3.md | grep -q 'iOS only' &&
  ! git_ cat-file -e HEAD:release-notes/next/a.txt 2> /dev/null && [[ -z "$(git_ status --porcelain)" ]]
check "it holds both versions and both notes, the fragments consumed" $?
in_order "^xcodebuild archive -project $repo/apps/mac/" '^gh api -X PATCH' "^xcodebuild archive -project $repo/apps/ios/"
check "the Mac is built and published before iOS is built" $?
[[ $(grep -c "^xcodebuild archive.* CURRENT_PROJECT_VERSION=$build\( \|$\)" "$work/log") == 2 ]]
check "both apps carry the release commit's build number ($build)" $?
[[ "$(uploads_of 26.3)" -ge 1 ]] && grep -q 'iOS only' "$store/asc/notes"
check "iOS goes to TestFlight with its own notes" $?
run -- "${both[@]}" --notes-approved
((status == 0)) && ! mac_archived && ! ios_archived && [[ "$(git_ rev-parse HEAD)" == "$commit" ]]
check "a re-run of a released pair rebuilds nothing" $?

# One app with nothing pending is skipped, not refused
make_repo
fragment c "NEW ios: iOS only. (#302)"
run -- all --version ios=26.3
((status == 3)) && waiting ios/26.3.md && [[ -z "$(git_ status --porcelain -- release-notes/mac)" ]] &&
  grep -q 'mac: nothing pending, skipped' "$work/out" && grep -q 'release.sh all --version ios=26.3 --notes-approved' "$work/out"
check "all skips an app with nothing pending and stops once for the other" $?
run -- all --version ios=26.3 --notes-approved
((status == 0)) && [[ -n "$(origin_tag ios/26.3)" && -z "$(git_ tag --list 'mac/*')" ]] && ! mac_archived &&
  [[ "$(git_ log -1 --format=%s)" == "chore: release Percolator 26.3 for iOS" ]]
check "--notes-approved releases the one app alone" $?
make_repo
refuses "all with nothing pending for either app" -- all
grep -q 'nothing to release' "$work/out"; check "the nothing-pending refusal says so" $?

# A failure in the second app leaves the first released and the second resumable
make_repo
both_fragments
run -- "${both[@]}"
run STUB_IOS_EXPORT_FAIL=1 -- "${both[@]}" --notes-approved
commit=$(git_ rev-parse HEAD)
((status != 0)) && [[ "$(origin_tag mac/26.4)" == "$commit" && "$(git -C "$origin" rev-parse main)" == "$commit" ]] &&
  [[ -z "$(ios_tags)" && -z "$(git -C "$origin" tag --list 'ios/*')" && -z "$(git_ status --porcelain)" ]] &&
  git_ show HEAD:release-notes/ios/26.3.md | grep -q 'iOS only' && [[ "$(releases)" == 1 ]]
check "an iOS failure leaves the Mac published and the shared commit pushed, without an ios tag" $?
grep -q 'scripts/release.sh all --version mac=26.4 --version ios=26.3 --notes-approved' "$work/out"
check "it names the command that resumes" $?
run -- all --status
[[ "$(status_of mac)" == "::state mac 26.4 released https://github.com/owner/app/releases/tag/mac/26.4" &&
  "$(status_of ios)" == "::state ios 26.3 committed" ]]
check "--status: the combined commit pushed, its ios tag still missing" $?
run -- "${both[@]}" --notes-approved
((status == 0)) && [[ "$(origin_tag ios/26.3)" == "$commit" && "$(git_ rev-parse HEAD)" == "$commit" ]] && ! mac_archived && ios_archived
check "the re-run tags and releases iOS on the same commit, never rebuilding the Mac" $?
make_repo
both_fragments
run -- "${both[@]}" --preflight-only
((status == 0)) && [[ "$(grep -c -x '::phase preflight done' "$work/out")" == 2 ]] && ! mac_archived && ! ios_archived &&
  [[ -z "$(git_ status --porcelain)" && "$(git_ rev-parse HEAD)" == "$base" ]]
check "all --preflight-only runs both apps' gates and compiles nothing" $?
make_repo
both_fragments
run -- "${both[@]}"
run STUB_IOS_EXPORT_FAIL=1 -- "${both[@]}" --notes-approved
commit=$(git_ rev-parse HEAD)
run -- ios --version 26.3 --dry-run
((status == 0)) && ios_archived && [[ "$(git_ rev-parse HEAD)" == "$commit" && -z "$(ios_tags)" && -z "$(git_ status --porcelain)" ]] &&
  grep -q 'dry run: dropped ios/26.3' "$work/out" && ! grep -q 'Re-run to release it' "$work/out"
check "an iOS dry run on the combined commit drops only its tag, keeping the commit" $?
run -- ios --version 26.3
((status == 0)) && [[ "$(origin_tag ios/26.3)" == "$(origin_tag mac/26.4)" ]]
check "a plain ios run also releases the iOS half of a pushed combined commit" $?

# A failure in the first app stops before the second: the shared commit is on main, no tag
make_repo
both_fragments
run -- "${both[@]}"
run STUB_NOTARY_FAIL=.zip -- "${both[@]}" --notes-approved
((status != 0)) && ! ios_archived && [[ -z "$(git_ tag --list)" ]] && landed_untagged mac && landed_untagged ios
check "a Mac failure leaves the shared commit on main, untagged, and never starts iOS" $?
commit=$(git_ rev-parse HEAD)
run -- all --status
[[ "$(status_of mac)" == "::state mac 26.4 committed" && "$(status_of ios)" == "::state ios 26.3 committed" ]]
check "--status: both halves of a landed combined commit are committed" $?
run -- "${both[@]}" --notes-approved
((status == 0)) && [[ "$(git_ rev-parse HEAD)" == "$commit" ]] && [[ -n "$(origin_tag mac/26.4)" && "$(origin_tag mac/26.4)" == "$(origin_tag ios/26.3)" ]]
check "... and the next approved run releases both" $?

# One app alone beside the other's waiting notes: only its own notes go in its commit
make_repo
both_fragments
run -- "${both[@]}"
run -- mac --version 26.4 --notes-approved
((status == 0)) && git_ cat-file -e HEAD:release-notes/mac/26.4.md && ! git_ cat-file -e HEAD:release-notes/ios/26.3.md 2> /dev/null &&
  waiting ios/26.3.md && [[ "$(git_ log -1 --format=%s)" == "chore: release Percolator 26.4 for Mac" ]] &&
  git_ show HEAD:apps/ios/Config/Project.xcconfig | grep -q '^MARKETING_VERSION = 0.1$'
check "a Mac release beside waiting iOS notes commits only its own" $?
run -- ios --version 26.3 --notes-approved
((status == 0)) && [[ -n "$(origin_tag ios/26.3)" && "$(origin_tag ios/26.3)" != "$(origin_tag mac/26.4)" ]]
check "... and iOS then releases its waiting notes in its own commit" $?

# Dry run of both: each app's whole build, nothing kept
make_repo
both_fragments
run -- "${both[@]}" --dry-run
((status == 0)) && mac_archived && ios_archived && [[ "$(git_ rev-parse HEAD)" == "$base" && -z "$(git_ tag --list)" ]] &&
  [[ "$(git -C "$origin" rev-parse main)" == "$base" ]]
check "all --dry-run builds both apps and keeps no commit or tag" $?

# Versions per app
make_repo
both_fragments
refuses "all with a bare --version" -- all --version 26.4
grep -q 'mac=<v>' "$work/out"; check "the bare-version refusal says the form" $?
refuses "all with a version for an unknown app" -- all --version tv=1.2
refuses "all with a malformed app version" -- all --version mac=v1
refuses "an app=version for one app" -- mac --version mac=26.4
refuses "no app named (all listed)" -- --version 26.2
grep -q 'mac|ios|all' "$work/out"; check "the no-app refusal offers all" $?

# Betas (#1274, ADR 0041): YY.N-beta.K from a release commit on main; notes = every pending line, none consumed; a
# GitHub prerelease never latest, no Percolator.dmg, no website; the appcast item labelled; TestFlight group Beta.
make_repo
fragment a "NEW mac: Beta thing. (#400)"; fragment b "INTERNAL: Plumbing. (#401)"
run -- mac --version 26.4-beta.1
((status == 3)) && [[ "$(git_ status --porcelain --untracked-files=all)" == "?? release-notes/mac/beta/26.4-beta.1.md" ]] &&
  grep -q -x '::phase notes waiting release-notes/mac/beta/26.4-beta.1.md' "$work/out" &&
  grep -q 'mac --version 26.4-beta.1 --notes-approved' "$work/out" && no_archive
check "beta: the snapshot waits for the OK (exit 3), no fragment consumed" $?
build=$(($(git_ rev-list --count HEAD) + 1))
run -- mac --version 26.4-beta.1 --notes-approved
check "beta: a Mac beta exits 0" $((status == 0 ? 0 : 1))
commit=$(git_ rev-parse HEAD) d=$(rel_of mac/26.4-beta.1)
[[ "$(git_ log -1 --format=%s)" == "chore: release Percolator 26.4 beta 1 for Mac" &&
  "$(git -C "$origin" rev-parse main)" == "$commit" && "$(git -C "$origin" rev-parse 'refs/tags/mac/26.4-beta.1^{commit}')" == "$commit" ]]
check "beta: one release commit on main, tagged mac/26.4-beta.1, pushed" $?
git_ show HEAD:apps/mac/Config/Project.xcconfig | grep -q '^MARKETING_VERSION = 26.4$' &&
  git_ show HEAD:release-notes/mac/beta/26.4-beta.1.md | grep -q 'Beta thing' &&
  git_ cat-file -e HEAD:release-notes/next/a.txt && git_ cat-file -e HEAD:release-notes/next/b.txt &&
  ! git_ cat-file -e HEAD:release-notes/mac/26.4.md 2> /dev/null
check "beta: the commit sets MARKETING_VERSION 26.4 and the snapshot; fragments stay pending" $?
grep -q "^xcodebuild archive.* CURRENT_PROJECT_VERSION=$build\( \|$\)" "$work/log"; check "beta: the build number is the commit count" $?
[[ "$(cat "$d/prerelease")" == true && "$(cat "$d/draft")" == false && "$(cat "$d/title")" == "Percolator 26.4 beta 1" &&
  ! -s "$store/latest" ]] && grep -q '^gh api -X PATCH .*make_latest=false' "$work/log"
check "beta: a published GitHub prerelease, never made latest" $?
[[ -f "$d/assets/Percolator-26.4-beta.1.zip" && -f "$d/assets/Percolator-26.4-beta.1.dmg" && ! -e "$d/assets/Percolator.dmg" ]] &&
  grep -q '<sparkle:shortVersionString>26.4 beta 1</sparkle:shortVersionString>' "$d/assets/appcast.xml"
check "beta: zip and dmg named for the beta, no Percolator.dmg, the appcast item says 26.4 beta 1" $?
grep -q 'Beta thing' "$d/notes" && ! grep -q -e 'Earlier in' -e 'Plumbing' "$d/notes"; check "beta: its notes are the public pending lines, no history" $?
! grep -q '^website' "$work/log" && grep -q -x '::phase website skipped' "$work/out"; check "beta: no website deploy" $?
grep -q '^curl .*/beta/appcast.xml' "$work/log"; check "beta: the beta feed's builds are checked too" $?
run -- mac --version 26.4-beta.1
((status == 0)) && grep -q 'already published' "$work/out" && no_archive; check "beta: a re-run of a published beta resumes nothing" $?
run -- mac
((status == 0)) && grep -q 'Percolator 26.4 beta 1 is already published' "$work/out" && no_archive
check "beta: a bare re-run on the beta's tagged HEAD resumes that beta" $?
run STUB_BETA_FEED=https://example.com/beta.xml -- mac --version 26.4-beta.2 --dry-run
((status != 0)) && grep -q 'PercolatorBetaFeedURL' "$work/out"; check "beta: a build without the baked beta feed is refused" $?

# Beta versions: the next beta by default; ordered after every release and beta tag
make_repo
fragment a "NEW mac: Beta thing. (#400)"
git_ tag mac/26.3 HEAD~1; git_ tag mac/26.4-beta.1 HEAD~1; git_ tag mac/26.4-beta.2 HEAD~1; known_tags="mac/26.3 mac/26.4-beta.1 mac/26.4-beta.2 "
run PERCOLATOR_RELEASE_YEAR=26 -- mac --beta --dry-run
((status == 0)) && grep -q 'Releasing Percolator 26.4 beta 3' "$work/out"; check "beta: --beta picks the next beta of the next version" $?
git_ clean -fdq release-notes # (the dry run leaves its snapshot for review)
refuses "a beta below an existing beta" -- mac --version 26.4-beta.1 --notes-approved
refuses "a beta of a released version" -- mac --version 26.3-beta.9
refuses "--beta with a stable --version" -- mac --beta --version 26.5
refuses "--beta with --promote" -- mac --beta --promote

# A final of a version with betas: --promote or --no-promote, the person's call
refuses "a final with betas and neither --promote nor --no-promote" -- mac --version 26.4
grep -q 'mac/26.4-beta.2.*--promote.*--no-promote' "$work/out"; check "the refusal names the newest beta and both options" $?
run -- mac --version 26.4 --no-promote --dry-run
((status == 0)) && grep -q '^xcodebuild archive' "$work/log"; check "--no-promote builds the final afresh" $?
refuses "--promote of a version without betas" -- mac --version 26.5 --promote
refuses "--promote with a beta version" -- mac --version 26.4-beta.2 --promote
grep -q 'for a final release, not a beta (26.4-beta.2)' "$work/out"; check "--promote with a beta version says why" $?

# Deltas from betas too: the 3 newest published below this version, prereleases included
make_repo
fragment a "NEW mac: Beta thing. (#400)"
for t in mac/26.1 mac/26.2 mac/26.3 mac/26.4-beta.1; do seed_release "$t"; done
run -- mac --version 26.4-beta.2 --dry-run
[[ "$(downloads)" == "mac/26.2 mac/26.3 mac/26.4-beta.1 " ]] && grep -q '^generate_appcast.*| files: Percolator-26.2.zip Percolator-26.3.zip Percolator-26.4-beta.1.zip ' "$work/log"
check "beta: delta sources are the 3 newest published releases, betas included" $?
make_repo
fragment a "NEW mac: Final thing. (#400)"
for t in mac/26.2 mac/26.3 mac/26.4-beta.1 mac/26.4-beta.2 mac/26.4-beta.3; do seed_release "$t"; done
run -- mac --version 26.4 --no-promote --dry-run
[[ "$(downloads)" == "mac/26.3 mac/26.4-beta.2 mac/26.4-beta.3 " ]]
check "deltas: the newest stable release is always a source, betas fill the rest" $?

# The protocol window counts only stable releases of the other app (a beta never reached its stable users)
make_repo
proto 170 160; commit_all "old"; git_ tag mac/26.1
proto 175 165; commit_all "ios"; git_ tag ios/26.1-beta.1
proto 180 170; commit_all "raised floor"
known_tags="mac/26.1 "
refuses "a floor raised to a version only an iOS beta shipped (90+ days ago)" PERCOLATOR_RELEASE_NOW=$(($(date +%s) + 91 * 86400)) -- mac --version 26.2

# Status: an unfinished beta, a beta's waiting snapshot, the newest beta beside pending fragments
make_repo
fragment a "NEW mac: Beta thing. (#400)"
git_ tag mac/26.1-beta.1
run PERCOLATOR_RELEASE_YEAR=26 -- mac --status
[[ "$(status_of mac)" == "::state mac 26.1-beta.1 tagged" ]]; check "--status: an unfinished beta is reported at its stage" $?
seed_release mac/26.1-beta.1
run PERCOLATOR_RELEASE_YEAR=26 -- mac --status
[[ "$(status_of mac)" == "::state mac 26.1 pending 1 fragment beta=26.1-beta.1" ]]; check "--status: pending names the beta a final may promote" $?
git_ tag -d mac/26.1-beta.1 > /dev/null; rm -rf "$store/rel"/*
run -- mac --version 26.1-beta.1
run PERCOLATOR_RELEASE_YEAR=26 -- mac --status
[[ "$(status_of mac)" == "::state mac 26.1-beta.1 notes-waiting release-notes/mac/beta/26.1-beta.1.md" ]]
check "--status: a beta's waiting snapshot" $?
make_repo
git_ tag -a mac/26.2 -m x; git_ push -q origin mac/26.2
seed_release mac/26.3-beta.1
run PERCOLATOR_RELEASE_YEAR=26 -- mac --status
[[ "$(status_of mac)" == "::state mac 26.2 pushed" ]]; check "--status: an unfinished stable release comes before a newer beta" $?

# iOS betas: TestFlight group Beta (external, Beta App Review); a GitHub prerelease
echo key > "$work/AuthKey_TEST.p8"
make_repo
fragment a "NEW ios: Phone beta. (#402)"
run -- ios --version 26.3-beta.1
((status == 3)) && [[ -f "$repo/release-notes/ios/beta/26.3-beta.1.md" ]]; check "beta: an iOS beta's snapshot waits for the OK" $?
run -- ios --version 26.3-beta.1 --notes-approved
d=$(rel_of ios/26.3-beta.1)
((status == 0)) && [[ "$(cat "$store/asc/groups")" == Beta && -f "$store/asc/submitted" ]] && grep -q 'Phone beta' "$store/asc/notes" &&
  [[ "$(cat "$d/prerelease")" == true && "$(cat "$d/title")" == "Percolator 26.3 beta 1 for iOS" ]] &&
  [[ "$(git_ log -1 --format=%s)" == "chore: release Percolator 26.3 beta 1 for iOS" ]] &&
  git_ show HEAD:apps/ios/Config/Project.xcconfig | grep -q '^MARKETING_VERSION = 26.3$'
check "beta: an iOS beta goes to TestFlight group Beta (review submitted), a GitHub prerelease" $?
make_repo
fragment a "NEW ios: Phone beta. (#402)"
ios_refuses_tagged STUB_ASC_NO_BETA_GROUP=1 -- ios --version 26.3-beta.1; check "beta: refused without an external TestFlight group Beta" $?

# Both apps' betas: one review, one release commit, two beta tags
make_repo
both_fragments
beta_both=(all --beta --version mac=26.4-beta.1 --version ios=26.3-beta.1)
run -- "${beta_both[@]}"
((status == 3)) && waiting mac/beta/26.4-beta.1.md && waiting ios/beta/26.3-beta.1.md &&
  grep -q 'scripts/release.sh all --version mac=26.4-beta.1 --version ios=26.3-beta.1 --beta --notes-approved' "$work/out"
check "all --beta: both snapshots wait for one OK" $?
run -- "${beta_both[@]}" --notes-approved
commit=$(git_ rev-parse HEAD)
((status == 0)) && [[ "$(git_ log -1 --format=%s)" == "chore: release Percolator 26.4 beta 1 for Mac and 26.3 beta 1 for iOS" &&
  "$(origin_tag mac/26.4-beta.1)" == "$commit" && "$(origin_tag ios/26.3-beta.1)" == "$commit" ]] &&
  git_ cat-file -e HEAD:release-notes/next/a.txt
check "all --beta: one release commit tagged with both betas, fragments kept" $?
make_repo
both_fragments
run -- all --beta --version mac=26.4-beta.1 --version ios=26.4-beta.1; run -- all --beta --version mac=26.4-beta.1 --version ios=26.4-beta.1 --notes-approved
((status == 0)) && [[ "$(git_ log -1 --format=%s)" == "chore: release Percolator 26.4 beta 1 for Mac and iOS" ]]
check "all: one version for both apps is named once in the commit subject" $?

# Promotion (#1274): a final ships the newest beta's build: tag on the beta's commit, the beta's verified zip/dmg (local
# or downloaded, digest-checked), a stable appcast item, notes from the lines present at the beta, no rebuild
promote_setup() { # promote_setup: a published Mac beta 26.4-beta.1, then a fragment added after it
  make_repo
  fragment a "NEW mac: Beta thing. (#400)"
  run -- mac --version 26.4-beta.1; run -- mac --version 26.4-beta.1 --notes-approved
  beta_commit=$(git_ rev-parse HEAD)
  fragment z "FIXED mac: After the beta. (#409)"
  known_tags="mac/26.4-beta.1 "
}
promote_setup
run -- mac --version 26.4 --promote
((status == 3)) && grep -q 'Beta thing' "$repo/release-notes/mac/26.4.md" && ! grep -q 'After the beta' "$repo/release-notes/mac/26.4.md" &&
  [[ ! -e "$repo/release-notes/next/a.txt" && -f "$repo/release-notes/next/z.txt" ]] && no_archive
check "promote: the notes hold only the lines present at the beta; later ones stay pending" $?
run -- mac --version 26.4 --promote --notes-approved
d=$(rel_of mac/26.4) bd=$(rel_of mac/26.4-beta.1)
check "promote: exits 0" $((status == 0 ? 0 : 1))
[[ "$(origin_tag mac/26.4)" == "$beta_commit" && "$(git -C "$origin" rev-parse main)" == "$(git_ rev-parse HEAD)" &&
  "$(git_ rev-parse HEAD^)" == "$base" && "$(git_ log -1 --format=%s)" == "chore: release Percolator 26.4 for Mac" ]] &&
  git_ log -1 --format=%b | grep -q "Promoted: mac/26.4-beta.1's build" && git_ cat-file -e HEAD:release-notes/next/z.txt
check "promote: mac/26.4 tags the beta's commit; a notes commit on main, the later fragment kept" $?
no_archive && ! grep -q '^xcrun notarytool submit' "$work/log" && ! grep -q '^gh run list' "$work/log"; check "promote: nothing is rebuilt, notarized or CI-checked" $?
cmp -s "$d/assets/Percolator-26.4.zip" "$bd/assets/Percolator-26.4-beta.1.zip" && cmp -s "$d/assets/Percolator.dmg" "$bd/assets/Percolator-26.4-beta.1.dmg" &&
  [[ ! -e "$d/assets/Percolator-$(git_ rev-list --count "$beta_commit").dSYMs.zip" ]]
check "promote: the release ships the beta's exact zip and dmg (its dSYMs stay on the beta's release)" $?
[[ "$(cat "$d/draft")" == false && ! -e "$d/prerelease" && "$(cat "$store/latest")" == "$(basename "$d")" ]] &&
  grep -q '<sparkle:shortVersionString>26.4</sparkle:shortVersionString>' "$d/assets/appcast.xml"
check "promote: published as latest with a stable appcast item" $?
grep -q '^generate_appcast.*--download-url-prefix https://github.com/owner/app/releases/download/mac/26.4/ ' "$work/log" &&
  grep -q '^generate_appcast.*| files: Percolator-26.4.md Percolator-26.4.zip | ' "$work/log"
check "promote: the appcast's enclosure is the final's; no delta from the promoted beta (the same build)" $?
grep -q '^website deploy' "$work/log"; check "promote: the website is refreshed" $?

promote_setup
rm -rf "$repo/build/release/26.4-beta.1"
run STUB_DOWNLOAD_CORRUPT=Percolator-26.4-beta.1.zip -- mac --version 26.4 --promote; run STUB_DOWNLOAD_CORRUPT=Percolator-26.4-beta.1.zip -- mac --version 26.4 --promote --notes-approved
main_unmoved() { [[ "$(git -C "$origin" rev-parse main)" == "$base" && -z "$(origin_tag mac/26.4)" ]]; }
((status != 0)) && grep -q "isn't mac/26.4-beta.1's" "$work/out" && main_unmoved && [[ -z "$(git_ tag --list mac/26.4)" ]]
check "promote: a downloaded beta asset that isn't the published one stops before the push" $?
run -- mac --version 26.4 --promote --notes-approved
((status == 0)) && grep -q '^gh release download mac/26.4-beta.1 .*Percolator-26.4-beta.1.zip' "$work/log" &&
  cmp -s "$(rel_of mac/26.4)/assets/Percolator-26.4.zip" "$(rel_of mac/26.4-beta.1)/assets/Percolator-26.4-beta.1.zip"
check "promote: without the local build, the beta's assets are downloaded" $?

promote_setup
rm -rf "$work/sparkle.fresh"
run SPARKLE_BIN="$work/sparkle.fresh" STUB_RESOLVE_SPARKLE="$sparkle" -- mac --version 26.4 --promote
((status == 3)) && grep -q "^xcodebuild -resolvePackageDependencies .*-clonedSourcePackagesDirPath $repo/build/release/SourcePackages" "$work/log"
resolved=$?
run SPARKLE_BIN="$work/sparkle.fresh" -- mac --version 26.4 --promote --notes-approved
((resolved == 0 && status == 0)) && no_archive && ! grep -q '^xcodebuild -resolvePackageDependencies' "$work/log"
check "promote: without Sparkle's tools in this checkout, the pinned package is resolved, nothing archived" $?
promote_setup
rm -rf "$sparkle.empty"; mkdir -p "$sparkle.empty"
run SPARKLE_BIN="$sparkle.empty" -- mac --version 26.4 --promote
((status != 0)) && grep -q 'no generate_appcast' "$work/out" && main_unmoved && [[ -z "$(git_ tag --list mac/26.4)" && ! -e "$repo/release-notes/mac/26.4.md" ]]
check "promote: Sparkle's tools missing after the resolve stop the preflight, before the notes" $?

promote_setup
run -- mac --version 26.4 --promote --dry-run
((status == 0)) && main_unmoved && [[ -z "$(git_ tag --list mac/26.4)" && "$(git_ rev-parse HEAD)" == "$base" ]] && no_archive
check "promote: a dry run checks and drops the notes commit and tag" $?
run STUB_UPLOAD_FAIL="99 HTTP 500" -- mac --version 26.4 --promote; run STUB_UPLOAD_FAIL="99 HTTP 500" -- mac --version 26.4 --promote --notes-approved
((status != 0)) && [[ "$(origin_tag mac/26.4)" == "$beta_commit" ]]; check "promote: a failed upload leaves it pushed" $?
run -- mac --version 26.4
((status == 0)) && no_archive && [[ "$(cat "$(rel_of mac/26.4)/draft")" == false ]]; check "promote: a re-run publishes it, never rebuilding" $?

make_repo
fragment a "NEW mac: Beta thing. (#400)"
git_ tag mac/26.4-beta.1; known_tags="mac/26.4-beta.1 "
refuses "--promote of a beta that isn't published" -- mac --version 26.4 --promote

# iOS promotion: the beta's TestFlight build goes to Public (no upload); notes from the lines at the beta
make_repo
fragment a "NEW ios: Phone beta. (#402)"
run -- ios --version 26.3-beta.1; run -- ios --version 26.3-beta.1 --notes-approved
ios_beta=$(git_ rev-parse HEAD) ios_build=$(git_ rev-list --count HEAD)
run -- ios --version 26.3 --promote; run -- ios --version 26.3 --promote --notes-approved
((status == 0)) && [[ "$(origin_tag ios/26.3)" == "$ios_beta" && "$(uploads_of 26.3)" == 0 ]] && grep -q -x Public "$store/asc/groups" &&
  grep -q "^asc .*builds info .*--build-number $ios_build" "$work/log" && [[ ! -e "$(rel_of ios/26.3)/prerelease" ]]
check "promote: an iOS final adds the beta's build to Public, uploads nothing" $?
make_repo
fragment a "NEW ios: Phone beta. (#402)"
run -- ios --version 26.3-beta.1; run -- ios --version 26.3-beta.1 --notes-approved
rm -f "$store/asc/uploaded/"*
ios_refuses_tagged -- ios --version 26.3 --promote; grep -q 'TestFlight has no build' "$work/out"
check "promote: refused when TestFlight lacks the beta's build" $?

# Both apps promoted: one notes review, one notes commit, each tag on its beta's commit
make_repo
both_fragments
run -- all --beta --version mac=26.4-beta.1 --version ios=26.3-beta.1; run -- all --beta --version mac=26.4-beta.1 --version ios=26.3-beta.1 --notes-approved
beta_commit=$(git_ rev-parse HEAD)
run -- all --promote --version mac=26.4 --version ios=26.3
((status == 3)) && waiting mac/26.4.md && waiting ios/26.3.md; check "all --promote: both apps' notes wait for one OK" $?
run -- all --promote --version mac=26.4 --version ios=26.3 --notes-approved
((status == 0)) && [[ "$(origin_tag mac/26.4)" == "$beta_commit" && "$(origin_tag ios/26.3)" == "$beta_commit" ]] &&
  [[ "$(git_ log -1 --format=%s)" == "chore: release Percolator 26.4 for Mac and 26.3 for iOS" && "$(git_ rev-parse HEAD^)" == "$beta_commit" ]] &&
  ! mac_archived && ! ios_archived
check "all --promote: one notes commit for both, each tag on the betas' commit, nothing rebuilt" $?
make_repo
both_fragments
run -- all --beta --version mac=26.4-beta.1 --version ios=26.4-beta.1; run -- all --beta --version mac=26.4-beta.1 --version ios=26.4-beta.1 --notes-approved
run -- all --promote --version mac=26.4 --version ios=26.4; run -- all --promote --version mac=26.4 --version ios=26.4 --notes-approved
((status == 0)) && [[ "$(git_ log -1 --format=%s)" == "chore: release Percolator 26.4 for Mac and iOS" ]]
check "all --promote: one version for both apps is named once in the commit subject" $?
make_repo
both_fragments
run -- all --beta --version mac=26.4-beta.1 --version ios=26.3-beta.1; run -- all --beta --version mac=26.4-beta.1 --version ios=26.3-beta.1 --notes-approved
beta_commit=$(git_ rev-parse HEAD)
fragment z "FIXED mac: After the beta. (#409)"
run -- all --promote --version mac=26.4 --version ios=26.3
run STUB_ASC_NO_GROUP=1 -- all --promote --version mac=26.4 --version ios=26.3 --notes-approved
((status != 0)) && [[ "$(origin_tag mac/26.4)" == "$beta_commit" && -z "$(origin_tag ios/26.3)" ]]; check "all --promote: iOS failing leaves the Mac released" $?
run PERCOLATOR_RELEASE_YEAR=26 -- all --status
[[ "$(status_of ios)" == "::state ios 26.3 committed promote" ]]; check "--status: the iOS half of a promotion is committed, to promote" $?
run -- all --promote --notes-approved
((status == 0)) && [[ "$(origin_tag ios/26.3)" == "$beta_commit" ]] && grep -q 'Percolator 26.4 is already published' "$work/out" &&
  git_ cat-file -e HEAD:release-notes/next/z.txt
check "all --promote: the re-run (no versions, a Mac line pending since the beta) promotes iOS, the Mac already done" $?

# all --promote needs a beta for each app it releases (one notes commit promotes both)
make_repo
both_fragments
run -- mac --version 26.4-beta.1; run -- mac --version 26.4-beta.1 --notes-approved
known_tags="mac/26.4-beta.1 "
run -- all --promote --version mac=26.4 --version ios=26.3
((status != 0)) && grep -q 'ios has no beta of 26.3 to promote; release the apps one at a time' "$work/out" && ! grep -q '^==> ' "$work/out" &&
  [[ -z "$(git_ status --porcelain)" ]]
check "all --promote: refused when an app has no beta, before anything runs" $?

echo
if ((failures)); then echo "$failures failed"; exit 1; fi
echo "all passed"
