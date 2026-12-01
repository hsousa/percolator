#!/usr/bin/env bash
# Tests for scripts/dsyms against a stub gh (a release store in a folder), a stub `xcrun dwarfdump` (fake Mach-Os are
# text files with `uuid:<UUID>` lines) and a stub sleep; real ditto and shasum. Nothing reaches GitHub.
# Run: scripts/tests/test-dsyms.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
script="$here/../dsyms"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
bin="$work/bin"
store="$work/store" # <store>/<tag>/<asset>: the releases of the stub repo
mkdir -p "$bin"

cat > "$bin/xcrun" << 'STUB'
#!/usr/bin/env bash
[[ "$1 $2" == "dwarfdump --uuid" ]] || { echo "xcrun stub: unexpected $*" >&2; exit 2; }
path=$3
if [[ -d "$path" ]]; then lines=$(grep -rh '^uuid:' "$path" 2> /dev/null); else lines=$(grep -h '^uuid:' "$path" 2> /dev/null); fi
[[ -n "$lines" ]] || { echo "error: $path: The file was not recognized as a valid object file" >&2; exit 1; }
while IFS= read -r line; do echo "UUID: ${line#uuid:} (arm64) $path"; done <<< "$lines"
STUB

# STUB_FAIL_UPLOAD="<n> <message>": the first n uploads fail with that message (counted in $work/upload-failures).
# STUB_DIGEST: the digest listed for every asset instead of the real one. STUB_STATE: its state (default uploaded).
# STUB_CORRUPT: downloads get other bytes.
cat > "$bin/gh" << 'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$STUB_LOG"
option() { local a=("$@") i; for ((i = 0; i < ${#a[@]}; i++)); do [[ "${a[i]}" == "$OPT" ]] && echo "${a[i + 1]}"; done; }
case "$1 $2" in
  "api repos/"*)
    tag=${2##*/}
    [[ -d "$STORE/$tag" ]] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    # The --jq filter selects one asset by name; the stub answers for the only asset a release ever has.
    name=$(sed -n 's/.*select(.name == "\([^"]*\)").*/\1/p' <<< "$4")
    if [[ -f "$STORE/$tag/$name" ]]; then
      digest=${STUB_DIGEST:-sha256:$(shasum -a 256 "$STORE/$tag/$name" | cut -d' ' -f1)}
      echo "${STUB_STATE:-uploaded} $digest"
    fi ;;
  "release create") mkdir -p "$STORE/$3" ;;
  "release upload")
    if [[ -n "${STUB_FAIL_UPLOAD:-}" ]]; then
      count=$(cat "$WORK/upload-failures" 2> /dev/null || echo 0)
      if ((count < ${STUB_FAIL_UPLOAD%% *})); then
        echo $((count + 1)) > "$WORK/upload-failures"
        echo "${STUB_FAIL_UPLOAD#* }" >&2; exit 1
      fi
    fi
    [[ -d "$STORE/$3" ]] || { echo "release not found" >&2; exit 1; }
    cp "$4" "$STORE/$3/" ;;
  "release download")
    name=$(OPT=--pattern option "$@"); dir=$(OPT=--dir option "$@")
    [[ -f "$STORE/$3/$name" ]] || { echo "no assets match" >&2; exit 1; }
    if [[ -n "${STUB_CORRUPT:-}" ]]; then echo corrupt > "$dir/$name"; else cp "$STORE/$3/$name" "$dir/"; fi ;;
  *) echo "gh stub: unexpected $*" >&2; exit 2 ;;
esac
STUB
printf '#!/usr/bin/env bash\necho "sleep $*" >> "$STUB_LOG"\n' > "$bin/sleep"
printf '#!/usr/bin/env bash\necho "xcrun: error: unable to find utility dwarfdump" >&2; exit 72\n' > "$bin/xcrun-broken"
# ditto that fails making the zip (a full disk), after the staging copy.
printf '#!/usr/bin/env bash\n[[ "$1" == -c ]] && { echo "ditto: No space left on device" >&2; exit 1; }\nexec ditto "$@"\n' > "$bin/ditto-full"
chmod +x "$bin/"*

kept="$work/kept"
run() { # run [env assignments...] -- <dsyms args>; sets $status, the calls in $work/log, the output in $work/out
  local assignments=()
  while [[ "$1" != -- ]]; do assignments+=("$1"); shift; done
  shift
  : > "$work/log"
  rm -f "$work/upload-failures"
  rm -rf "$work/tmp"; mkdir -p "$work/tmp"
  env STUB_LOG="$work/log" STORE="$store" WORK="$work" GH="$bin/gh" XCRUN="$bin/xcrun" TMPDIR="$work/tmp" \
    PERCOLATOR_DSYMS_SLEEP="$bin/sleep" PERCOLATOR_DSYMS_DIR="$kept" PERCOLATOR_SYMBOLS_REPO=owner/symbols \
    PERCOLATOR_RELEASE_ROOT="$work/not-a-checkout" \
    ${assignments[@]+"${assignments[@]}"} "$script" "$@" > "$work/out" 2>&1 < /dev/null
  status=$?
}
check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out"; fi
}
calls() { grep -c "^gh $1" "$work/log"; }

# A release: an exported app (our binaries, a framework, a non-Mach-O executable) and its archive's dSYMs.
archive="$work/Percolator.xcarchive"
app="$work/export/Percolator.app"
macho() { mkdir -p "$(dirname "$1")"; echo "uuid:$2" > "$1"; chmod +x "$1"; }
dsym() { mkdir -p "$archive/dSYMs/$1.dSYM/Contents/Resources/DWARF"; echo "uuid:$2" > "$archive/dSYMs/$1.dSYM/Contents/Resources/DWARF/$1"; }
make_release() {
  rm -rf "$archive" "$work/export"
  macho "$app/Contents/MacOS/Percolator" AAAA-0001
  macho "$app/Contents/Helpers/percolatord" AAAA-0002
  macho "$app/Contents/Helpers/xcslot" AAAA-0003
  macho "$app/Contents/Helpers/Percolator Menu.app/Contents/MacOS/Percolator Menu" AAAA-0004
  host="$app/Contents/Helpers/Percolator Browser Host.app/Contents"
  macho "$host/MacOS/Percolator Browser Host" AAAA-0005
  macho "$host/Frameworks/Percolator Browser Host Helper (GPU).app/Contents/MacOS/Percolator Browser Host Helper (GPU)" AAAA-0006
  # Third-party, no dSYM: skipped.
  macho "$host/Frameworks/Chromium Embedded Framework.framework/Chromium Embedded Framework" FFFF-0001
  macho "$app/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle" FFFF-0002
  printf '#!/bin/sh\n' > "$app/Contents/Helpers/script"; chmod +x "$app/Contents/Helpers/script"
  dsym Percolator.app AAAA-0001
  dsym percolatord AAAA-0002
  dsym xcslot AAAA-0003
  dsym "Percolator Menu.app" AAAA-0004
  dsym "Percolator Browser Host" AAAA-0005
  dsym "Percolator Browser Host Helper (GPU)" AAAA-0006
}
zip="$kept/Percolator-42.dSYMs.zip"

# collect
make_release
run -- collect "$archive" "$app" 42
check "collect exits 0 when every binary has its dSYM" $((status == 0 ? 0 : 1))
listing=$(unzip -Z1 "$zip" 2> /dev/null)
grep -q '^Percolator-42.dSYMs/percolatord.dSYM/Contents/Resources/DWARF/percolatord$' <<< "$listing" &&
  grep -q '^Percolator-42.dSYMs/Percolator Browser Host Helper (GPU).dSYM/' <<< "$listing"
check "the zip holds the archive's dSYMs under Percolator-<build>.dSYMs" $?
unzip -p "$zip" Percolator-42.dSYMs/uuids.txt 2> /dev/null | grep -q '^AAAA-0002 arm64 percolatord.dSYM$'
check "the zip lists each dSYM's UUIDs in uuids.txt" $?
[[ ! -e "$zip.partial" ]]; check "no partial zip is left" $?

make_release
rm -rf "$archive/dSYMs/percolatord.dSYM" "$zip"
run -- collect "$archive" "$app" 42
((status != 0)) && grep -q 'Contents/Helpers/percolatord (arm64, AAAA-0002)' "$work/out" && [[ ! -e "$zip" ]]
check "collect refuses a binary without a dSYM, naming it, and keeps no zip" $?

make_release
dsym "Percolator Browser Host Helper (GPU)" BBBB-9999
run -- collect "$archive" "$app" 42
((status != 0)) && grep -q 'Percolator Browser Host Helper (GPU) (arm64, AAAA-0006)' "$work/out"
check "collect refuses a dSYM of another build (UUID mismatch)" $?

make_release
rm -rf "$archive/dSYMs"
run -- collect "$archive" "$app" 42
((status != 0)) && grep -q 'no dSYMs in' "$work/out"; check "collect refuses an archive without dSYMs" $?

make_release
macho "$app/Contents/Helpers/libextra.dylib" AAAA-0007; chmod 644 "$app/Contents/Helpers/libextra.dylib"
run -- collect "$archive" "$app" 42
((status != 0)) && grep -q 'Contents/Helpers/libextra.dylib (arm64, AAAA-0007)' "$work/out"
check "collect refuses a loose dylib (no execute bit) without a dSYM" $?

make_release
rm -f "$zip"
run XCRUN="$bin/xcrun-broken" -- collect "$archive" "$app" 42
((status != 0)) && grep -q 'no UUID for the executable' "$work/out" && [[ ! -e "$zip" ]]
check "collect refuses when dwarfdump reads nothing, rather than checking nothing" $?

run DITTO="$bin/ditto-full" -- collect "$archive" "$app" 42
((status != 0)) && [[ ! -e "$zip" && ! -e "$zip.partial" && -z "$(ls -A "$work/tmp")" ]]
check "a failed zip leaves no partial zip and no temp files" $?
run -- collect "$archive" "$app" 42
((status == 0)) && [[ -z "$(ls -A "$work/tmp")" ]]; check "a kept zip leaves no temp files" $?

run -- collect "$archive" "$app" 4x2
((status != 0)) && grep -q "a build is the commit count" "$work/out"; check "a build that isn't a number is refused" $?

# upload
make_release
run -- collect "$archive" "$app" 42
run -- upload 42
((status == 0)) && cmp -s "$zip" "$store/build-42/Percolator-42.dSYMs.zip"
check "upload creates the build's release and uploads the zip" $?
grep -q '^gh release create build-42 --repo owner/symbols ' "$work/log" &&
  grep -q "^gh release upload build-42 $zip --repo owner/symbols --clobber" "$work/log"
check "the release is build-<build> in the symbols repo" $?
grep -q '^gh release create build-42 .*--latest=false' "$work/log" && ! grep -q -e '--target' "$work/log"
check "the release is never marked latest; outside a checkout it names no commit" $?
[[ "$(cat "$zip.uploaded" 2> /dev/null)" == "$(shasum -a 256 "$zip" | cut -d' ' -f1)" ]]
check "a verified upload is marked with its SHA-256" $?
(($(calls api) == 2)); check "the digest is read before and after the upload" $?

run -- upload 42
((status == 0)) && [[ ! -s "$work/log" ]]; check "an upload already marked makes no request" $?

rm -f "$zip.uploaded"
run -- upload 42
((status == 0)) && (($(calls "release upload") == 0)) && [[ -f "$zip.uploaded" ]]
check "a re-run finding the same digest in the repo sends nothing" $?

rm -f "$zip.uploaded"
echo stale > "$store/build-42/Percolator-42.dSYMs.zip"
run -- upload 42
((status == 0)) && (($(calls "release upload") == 1)) && cmp -s "$zip" "$store/build-42/Percolator-42.dSYMs.zip"
check "an asset with another digest is replaced" $?

rm -f "$zip.uploaded"
run STUB_STATE=starter -- upload 42
(($(calls "release upload") == 1)); check "a half-uploaded asset is uploaded again" $?

rm -rf "$store/build-42" "$zip.uploaded"
run STUB_FAIL_UPLOAD="2 HTTP 502: Bad Gateway (https://uploads.github.com/)" -- upload 42
((status == 0)) && (($(calls "release upload") == 3)) && grep -q '^sleep 2$' "$work/log" && grep -q '^sleep 4$' "$work/log"
check "a 5xx is retried with a growing wait" $?

rm -rf "$store/build-42" "$zip.uploaded"
run STUB_FAIL_UPLOAD="1 HTTP 429: rate limited" -- upload 42
((status == 0)) && (($(calls "release upload") == 2)); check "a 429 is retried" $?

rm -rf "$store/build-42" "$zip.uploaded"
run STUB_FAIL_UPLOAD="1 Post https://uploads.github.com/: read: connection reset by peer" -- upload 42
((status == 0)) && (($(calls "release upload") == 2)); check "a network error is retried" $?

rm -rf "$store/build-42" "$zip.uploaded"
run STUB_FAIL_UPLOAD="9 HTTP 422: Validation Failed" -- upload 42
((status != 0)) && (($(calls "release upload") == 1)) && [[ ! -e "$zip.uploaded" ]] && grep -q 'HTTP 422' "$work/out"
check "another 4xx fails at once, unmarked" $?

rm -rf "$store/build-42" "$zip.uploaded"
run STUB_FAIL_UPLOAD="9 HTTP 503" PERCOLATOR_DSYMS_ATTEMPTS=3 -- upload 42
((status != 0)) && (($(calls "release upload") == 3)) && [[ ! -e "$zip.uploaded" ]]
check "retries stop after PERCOLATOR_DSYMS_ATTEMPTS" $?

rm -rf "$store/build-42" "$zip.uploaded"
run STUB_FAIL_UPLOAD="9 To get started with GitHub CLI, please run:  gh auth login" -- upload 42
((status != 0)) && (($(calls "release upload") == 1)) && ! grep -q '^sleep' "$work/log"
check "a failure that isn't 5xx, 429 or the network (signed out) isn't retried" $?

rm -rf "$store/build-42" "$zip.uploaded"
run STUB_DIGEST=sha256:0000 -- upload 42
((status != 0)) && [[ ! -e "$zip.uploaded" ]] && grep -q "has digest 'sha256:0000'" "$work/out"
check "an upload whose listed digest doesn't match fails, unmarked" $?

run -- upload 43
((status != 0)) && grep -q 'no kept dSYMs for build 43' "$work/out"; check "uploading a build never collected fails" $?

# The release's tag goes on the commit built.
checkout="$work/checkout"
git init -q "$checkout"
git -C "$checkout" -c user.name=Test -c user.email=test@example.com -c commit.gpgsign=false commit -q --allow-empty -m one
sha=$(git -C "$checkout" rev-parse HEAD)
rm -rf "$store" "$kept"
make_release
run PERCOLATOR_RELEASE_ROOT="$checkout" -- collect "$archive" "$app" 42
run -- upload 42
grep -q "^gh release create build-42 --repo owner/symbols --target $sha --latest=false " "$work/log"
check "the release's tag targets the commit the dSYMs were built from" $?
rm -f "$zip.uploaded"
run PERCOLATOR_SYMBOLS_REPO= -- upload 42
grep -q '^gh api repos/hsousa/percolator/releases/tags/build-42 ' "$work/log"; check "the default repo is hsousa/percolator" $?

# upload with no build: every pending zip, never a dry run's
rm -rf "$store" "$kept"
make_release
run -- collect "$archive" "$app" 41
run -- collect "$archive" "$app" 42
touch "$kept/Percolator-41.dSYMs.zip.pending"
run -- upload
((status == 0)) && (($(calls "release upload") == 1)) && [[ -f "$store/build-41/Percolator-41.dSYMs.zip" && ! -e "$store/build-42" ]] &&
  [[ ! -e "$kept/Percolator-41.dSYMs.zip.pending" ]]
check "upload with no build sends only the pending zips and clears their mark" $?
run -- upload
((status == 0)) && [[ ! -s "$work/log" ]] && grep -q 'no pending dSYMs' "$work/out"; check "upload with nothing pending does nothing" $?
touch "$kept/Percolator-x.dSYMs.zip.pending" "$kept/Percolator-42.dSYMs.zip.pending"
run -- upload
((status != 0)) && grep -q "got 'x'" "$work/out" && [[ -f "$store/build-42/Percolator-42.dSYMs.zip" ]]
check "a stray pending mark fails but the others still upload" $?
rm -f "$kept/Percolator-x.dSYMs.zip.pending"

# release
rm -rf "$store" "$kept"
make_release
run -- release "$archive" "$app" 42
((status == 0)) && [[ -f "$zip" && ! -s "$work/log" ]]; check "release without --upload collects and contacts nobody" $?
run STUB_FAIL_UPLOAD="9 HTTP 500" PERCOLATOR_DSYMS_ATTEMPTS=1 -- release "$archive" "$app" 42 --upload
((status == 0)) && grep -q 'warning: dSYMs not uploaded' "$work/out" && [[ -f "$zip" && ! -e "$zip.uploaded" ]]
check "a failed upload in release only warns and keeps the zip" $?
run -- release "$archive" "$app" 45
run -- release "$archive" "$app" 43 --upload
((status == 0)) && [[ -f "$store/build-42/Percolator-42.dSYMs.zip" && -f "$store/build-43/Percolator-43.dSYMs.zip" ]]
check "the next release uploads the one that failed too" $?
[[ ! -e "$store/build-45" ]]; check "a dry run's zip is never uploaded by a later release" $?
run GH="$work/no-gh" -- release "$archive" "$app" 46 --upload
((status == 0)) && grep -q 'not found' "$work/out" && grep -q 'warning: dSYMs not uploaded' "$work/out" &&
  [[ -f "$kept/Percolator-46.dSYMs.zip.pending" ]]
check "release --upload without gh warns and keeps the zip pending" $?
make_release
rm -rf "$archive/dSYMs/xcslot.dSYM"
run -- release "$archive" "$app" 44 --upload
((status != 0)) && [[ ! -s "$work/log" ]]; check "release stops on a missing dSYM before any upload" $?
run -- release "$archive" "$app" 44 --publish
((status != 0)) && grep -q 'unknown option --publish' "$work/out"; check "release refuses an unknown option" $?

# fetch
dest="$work/fetched"
run -- fetch 42 "$dest"
((status == 0)) && [[ -f "$dest/Percolator-42.dSYMs/percolatord.dSYM/Contents/Resources/DWARF/percolatord" ]] &&
  grep -q 'AAAA-0002 arm64 percolatord.dSYM' "$work/out"
check "fetch unzips the build's dSYMs and prints their UUIDs" $?
grep -q '^gh release download build-42 --repo owner/symbols --pattern Percolator-42.dSYMs.zip ' "$work/log"
check "fetch downloads the build's asset" $?
rm -rf "$dest"
run STUB_CORRUPT=1 -- fetch 42 "$dest"
((status != 0)) && grep -q 'but owner/symbols lists sha256:' "$work/out" && [[ ! -e "$dest/Percolator-42.dSYMs" ]]
check "fetch refuses a download whose SHA-256 isn't the listed digest" $?
run -- fetch 99 "$dest"
((status != 0)) && grep -q 'no release build-99 in owner/symbols' "$work/out"; check "fetch of an unknown build fails" $?
run STUB_STATE=starter -- fetch 42 "$dest"
((status != 0)) && grep -q 'has no complete' "$work/out"; check "fetch refuses a half-uploaded asset" $?
run HOME="$work/home" -- fetch 42
((status == 0)) && [[ -d "$work/home/Library/Developer/Percolator/dSYMs/Percolator-42.dSYMs/percolatord.dSYM" ]]
check "fetch defaults to ~/Library/Developer/Percolator/dSYMs" $?

run -- bogus
((status != 0)) && grep -q 'unknown command bogus' "$work/out"; check "an unknown command is refused" $?

if ((failures)); then echo "$failures failure(s)"; exit 1; fi
echo "all passed"
