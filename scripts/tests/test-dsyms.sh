#!/usr/bin/env bash
# Tests for scripts/dsyms (and its scripts/github-release.sh) against a stub gh (a release store in a folder), a stub `xcrun dwarfdump` (fake Mach-Os are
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

# The store: <store>/<tag>/<asset>, one release per folder. `gh api .../releases` lists it as GitHub's JSON, filtered
# by the caller's --jq with the real jq (scripts/github-release.sh). STUB_DIGEST: the digest listed for every asset
# instead of the real one. STUB_STATE: its state (default uploaded). STUB_CORRUPT: downloads get other bytes.
# STUB_FAIL_LIST="<n> <message>": the first n listings fail with that message.
cat > "$bin/gh" << 'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$STUB_LOG"
option() { local a=("$@") i; for ((i = 0; i < ${#a[@]}; i++)); do [[ "${a[i]}" == "$OPT" ]] && echo "${a[i + 1]}"; done; }
case "$1 $2" in
  "api repos/"*/releases\?*)
    if [[ -n "${STUB_FAIL_LIST:-}" ]]; then
      count=$(cat "$WORK/list-failures" 2> /dev/null || echo 0)
      if ((count < ${STUB_FAIL_LIST%% *})); then
        echo $((count + 1)) > "$WORK/list-failures"; echo "${STUB_FAIL_LIST#* }" >&2; exit 1
      fi
    fi
    json='['
    sep=
    # A tag may hold a slash (mac/26.2): every folder holding files is a release.
    for release in $(find "$STORE" -type f -exec dirname {} \; 2> /dev/null | LC_ALL=C sort -u); do
      tag=${release#"$STORE/"}; release="$release/"
      assets= asep=
      for file in "$release"*; do
        [[ -f "$file" ]] || continue
        digest=${STUB_DIGEST:-sha256:$(shasum -a 256 "$file" | cut -d' ' -f1)}
        assets+="$asep{\"name\":\"$(basename "$file")\",\"state\":\"${STUB_STATE:-uploaded}\",\"digest\":\"$digest\"}"; asep=,
      done
      json+="$sep{\"tag_name\":\"$tag\",\"draft\":false,\"assets\":[$assets]}"; sep=,
    done
    json+=']'
    jq -r "$(OPT=--jq option "$@")" <<< "$json" ;;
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
  rm -f "$work/list-failures"
  rm -rf "$work/tmp"; mkdir -p "$work/tmp"
  env STUB_LOG="$work/log" STORE="$store" WORK="$work" GH="$bin/gh" XCRUN="$bin/xcrun" TMPDIR="$work/tmp" \
    PERCOLATOR_DSYMS_SLEEP="$bin/sleep" PERCOLATOR_DSYMS_DIR="$kept" PERCOLATOR_SYMBOLS_REPO=owner/symbols \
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

# fetch: from whichever release holds the build's zip (the app release it shipped with)
rm -rf "$store" "$kept"
make_release
run -- collect "$archive" "$app" 42
mkdir -p "$store/mac/26.1" "$store/mac/26.2"
echo other > "$store/mac/26.1/Percolator-26.1.zip"
cp "$zip" "$store/mac/26.2/"
dest="$work/fetched"
run -- fetch 42 "$dest"
((status == 0)) && [[ -f "$dest/Percolator-42.dSYMs/percolatord.dSYM/Contents/Resources/DWARF/percolatord" ]] &&
  grep -q 'AAAA-0002 arm64 percolatord.dSYM' "$work/out"
check "fetch unzips the build's dSYMs and prints their UUIDs" $?
grep -q '^gh release download mac/26.2 --repo owner/symbols --pattern Percolator-42.dSYMs.zip ' "$work/log"
check "fetch downloads the asset from the release holding it" $?
rm -rf "$dest"
run STUB_CORRUPT=1 -- fetch 42 "$dest"
((status != 0)) && grep -q 'but owner/symbols lists sha256:' "$work/out" && [[ ! -e "$dest/Percolator-42.dSYMs" ]]
check "fetch refuses a download whose SHA-256 isn't the listed digest" $?
run -- fetch 99 "$dest"
((status != 0)) && grep -q 'no release in owner/symbols holds Percolator-99.dSYMs.zip' "$work/out"; check "fetch of an unknown build fails" $?
run STUB_STATE=starter -- fetch 42 "$dest"
((status != 0)) && grep -q 'has no complete' "$work/out"; check "fetch refuses a half-uploaded asset" $?
run STUB_FAIL_LIST="2 HTTP 502: Bad Gateway" -- fetch 42 "$dest"
((status == 0)) && grep -q '^sleep 2$' "$work/log" && grep -q '^sleep 4$' "$work/log"
check "a 5xx listing the releases is retried with a growing wait" $?
run STUB_FAIL_LIST="9 HTTP 503" PERCOLATOR_DSYMS_ATTEMPTS=2 -- fetch 42 "$dest"
((status != 0)) && (($(calls api) == 2)); check "retries stop after PERCOLATOR_DSYMS_ATTEMPTS" $?
run STUB_FAIL_LIST="9 To get started with GitHub CLI, please run:  gh auth login" -- fetch 42 "$dest"
((status != 0)) && (($(calls api) == 1)) && ! grep -q '^sleep' "$work/log"
check "a failure that isn't 5xx, 429 or the network (signed out) isn't retried" $?
run PERCOLATOR_SYMBOLS_REPO= -- fetch 42 "$dest"
grep -q '^gh api repos/hsousa/percolator/releases' "$work/log"; check "the default repo is hsousa/percolator" $?
run HOME="$work/home" -- fetch 42
((status == 0)) && [[ -d "$work/home/Library/Developer/Percolator/dSYMs/Percolator-42.dSYMs/percolatord.dSYM" ]]
check "fetch defaults to ~/Library/Developer/Percolator/dSYMs" $?

run -- bogus
((status != 0)) && grep -q 'unknown command bogus' "$work/out"; check "an unknown command is refused" $?
run -- upload 42
((status != 0)) && grep -q 'unknown command upload' "$work/out"; check "upload is gone (the app release carries the dSYMs)" $?

if ((failures)); then echo "$failures failure(s)"; exit 1; fi
echo "all passed"
