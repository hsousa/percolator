#!/usr/bin/env bash
# Tests for scripts/release-version.sh and scripts/release-notes/{create,compile,read,history,strip-refs,beta}.sh in a throwaway git repo.
# Run: scripts/tests/test-release-notes.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
scripts="$here/.."
version_sh="$scripts/release-version.sh"
create="$scripts/release-notes/create.sh"
compile="$scripts/release-notes/compile.sh"
read_sh="$scripts/release-notes/read.sh"
history_sh="$scripts/release-notes/history.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
repo="$work/repo"
export PERCOLATOR_RELEASE_ROOT="$repo"
export PERCOLATOR_RELEASE_YEAR=26
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out" 2> /dev/null; fi
}

# fresh: a new repo with one commit, the platform list and an empty release-notes/next.
fresh() {
  rm -rf "$repo"; mkdir -p "$repo/release-notes/next"
  printf 'mac\nios\n' > "$repo/release-notes/platforms"
  touch "$repo/release-notes/next/.gitkeep"
  git -C "$repo" init -q
  git -C "$repo" config user.name t; git -C "$repo" config user.email t@t
  git -C "$repo" add -A; git -C "$repo" commit -q -m init
}
next="$repo/release-notes/next"
note() { printf '%s\n' "$2" > "$next/$1.txt"; }     # note <name> <line>...
noten() { local f=$1; shift; printf '%s\n' "$@" > "$next/$f.txt"; }
run() { "$@" > "$work/out" 2>&1; }                  # captures stdout+stderr in $work/out
out_is() { [[ "$(cat "$work/out")" == "$1" ]]; }
out_has() { grep -qF -- "$1" "$work/out"; }
file_is() { [[ "$(cat "$1")" == "$2" ]]; }          # file_is <file> <exact content without trailing newline>
tag() { git -C "$repo" tag "$@"; }

# --- release-version.sh ---
fresh
run "$version_sh" mac; out_is "26.1"; check "version: no tags -> YY.1" $?
tag mac/26.1; tag mac/26.2
run "$version_sh" mac; out_is "26.3"; check "version: same year -> max + 1" $?
tag mac/26.9; tag mac/26.10
run "$version_sh" mac; out_is "26.11"; check "version: 26.10 outranks 26.9 (numeric)" $?
tag -a ios/26.4 -m ios
run "$version_sh" mac; out_is "26.11"; check "version: other platform's tags ignored" $?
run "$version_sh" ios; out_is "26.5"; check "version: annotated tag counted" $?
PERCOLATOR_RELEASE_YEAR=27 run "$version_sh" mac; out_is "27.1"; check "version: year change -> .1" $?
tag mac/25.40
PERCOLATOR_RELEASE_YEAR=25 run "$version_sh" mac; out_is "25.41"; check "version: earlier year resolved on its own" $?
tag mac/26.x; tag mac/26.3.1
run "$version_sh" mac; out_is "26.11"; check "version: non-numeric / extra-component tags ignored" $?
run "$version_sh" watch; [[ $? -ne 0 ]] && out_has "unknown platform"; check "version: unknown platform refused" $?
run "$version_sh"; [[ $? -ne 0 ]]; check "version: missing platform refused" $?
PERCOLATOR_RELEASE_YEAR=2026 run "$version_sh" mac; [[ $? -ne 0 ]] && out_has "two digits"; check "version: bad year refused" $?

# --- release-version.sh --beta (#1274): the next version's next beta; betas never move the stable count ---
fresh
run "$version_sh" mac --beta; out_is "26.1-beta.1"; check "beta: no tags -> YY.1-beta.1" $?
tag mac/26.1; tag mac/26.2
run "$version_sh" mac --beta; out_is "26.3-beta.1"; check "beta: first beta of the next version" $?
tag mac/26.3-beta.1
run "$version_sh" mac --beta; out_is "26.3-beta.2"; check "beta: the next beta of that version" $?
run "$version_sh" mac; out_is "26.3"; check "beta: a beta tag doesn't move the next stable version" $?
tag mac/26.3-beta.9; tag mac/26.3-beta.10
run "$version_sh" mac --beta; out_is "26.3-beta.11"; check "beta: beta numbers compare numerically" $?
tag ios/26.3-beta.20
run "$version_sh" mac --beta; out_is "26.3-beta.11"; check "beta: the other platform's betas are ignored" $?
tag mac/26.3
run "$version_sh" mac --beta; out_is "26.4-beta.1"; check "beta: after the final, betas of the next version" $?
run "$version_sh" mac --bogus; [[ $? -ne 0 ]]; check "version: unknown option refused" $?

# --- create.sh ---
fresh
run "$create" new "Browser tabs" 255; rc=$?
[[ $rc -eq 0 ]] && out_is "$next/255.txt" && file_is "$next/255.txt" "NEW: Browser tabs. (#255)"; check "create: no platform omits the list, appends '.', (#N)" $?
run "$create" Fixed "Crash on launch!" 12
file_is "$next/12.txt" "FIXED: Crash on launch! (#12)"; check "create: type case-insensitive, existing ! kept" $?
run "$create" internal "Why?" 9a876e1
file_is "$next/9a876e1.txt" "INTERNAL: Why? (9a876e1)"; check "create: commit hash ref -> (hash), ? kept" $?
run "$create" NEW --platform mac "Mac only" 300
file_is "$next/300.txt" "NEW mac: Mac only. (#300)"; check "create: --platform single" $?
run "$create" NEW "Both" --platform mac,ios 301
file_is "$next/301.txt" "NEW mac,ios: Both. (#301)"; check "create: --platform list, option anywhere" $?
run "$create" NEW "Dup" 255; [[ $? -ne 0 ]] && out_has "already exists"; check "create: existing file refused" $?
file_is "$next/255.txt" "NEW: Browser tabs. (#255)"; check "create: existing file untouched" $?
run "$create" NEW --platform watch "X" 400; [[ $? -ne 0 ]] && out_has "unknown platform" && [[ ! -e "$next/400.txt" ]]; check "create: unknown platform refused" $?
run "$create" NEW --platform mac,watch "X" 401; [[ $? -ne 0 && ! -e "$next/401.txt" ]]; check "create: one unknown platform in list refused" $?
run "$create" NEW --platform mac, "X" 402; [[ $? -ne 0 && ! -e "$next/402.txt" ]]; check "create: malformed platform list refused" $?
run "$create" CHANGED "X" 403; [[ $? -ne 0 ]] && out_has "type must be"; check "create: bad type refused" $?
run "$create" NEW "X"; [[ $? -ne 0 ]]; check "create: missing ref refused" $?
run "$create" NEW "X" 1 extra; [[ $? -ne 0 ]]; check "create: extra argument refused" $?
run "$create" NEW "  " 404; [[ $? -ne 0 && ! -e "$next/404.txt" ]]; check "create: blank note refused" $?
run "$create" NEW "X" "../evil"; [[ $? -ne 0 && ! -e "$repo/release-notes/evil.txt" ]]; check "create: path-like ref refused" $?
run "$create" NEW --platform; [[ $? -ne 0 ]]; check "create: --platform without value refused" $?

# --- compile.sh ---
fresh
run "$compile" mac 26.1; [[ $? -ne 0 ]] && out_has "no pending release notes" && [[ ! -e "$repo/release-notes/mac/26.1.md" ]]
check "compile: nothing pending errors, writes nothing" $?
note 1 "NEW ios: iOS only. (#1)"
run "$compile" mac 26.1; [[ $? -ne 0 ]] && out_has "no pending" && [[ ! -e "$repo/release-notes/mac/26.1.md" ]]
check "compile: only another platform's notes -> error" $?
file_is "$next/1.txt" "NEW ios: iOS only. (#1)"; check "compile: error leaves notes untouched" $?

fresh
note 2 "NEW mac: Mac thing. (#2)"
note 3 "FIXED mac,ios: Both fixed. (#3)"
note 4 "NEW: Everywhere. (#4)"
note 5 "INTERNAL ios: iOS internal. (#5)"
noten 6 "FIXED mac: Mac fix. (#6)" "INTERNAL mac: Mac chore. (#6)"
cp "$next/5.txt" "$work/five.before"
run "$compile" mac 26.1; rc=$?
[[ $rc -eq 0 ]] && out_is "$repo/release-notes/mac/26.1.md"; check "compile: prints the output path" $?
file_is "$repo/release-notes/mac/26.1.md" "## NEW
- Mac thing. (#2)
- Everywhere. (#4)

## FIXED
- Both fixed. (#3)
- Mac fix. (#6)

## INTERNAL
- Mac chore. (#6)"; check "compile: sections NEW, FIXED, INTERNAL in order, refs kept, other platforms excluded" $?
[[ ! -e "$next/2.txt" ]]; check "compile: mac-only file deleted" $?
[[ ! -e "$next/6.txt" ]]; check "compile: file whose lines are all consumed deleted" $?
file_is "$next/3.txt" "FIXED ios: Both fixed. (#3)"; check "compile: both-platform line keeps ios only" $?
file_is "$next/4.txt" "NEW ios: Everywhere. (#4)"; check "compile: no-list line expands to the other platforms" $?
cmp -s "$next/5.txt" "$work/five.before"; check "compile: other platform's file byte-identical" $?
[[ -e "$next/.gitkeep" ]]; check "compile: .gitkeep untouched" $?

run "$compile" ios 26.1; rc=$?
file_is "$repo/release-notes/ios/26.1.md" "## NEW
- Everywhere. (#4)

## FIXED
- Both fixed. (#3)

## INTERNAL
- iOS internal. (#5)"; check "compile: second platform picks up what is left" $?
[[ -z "$(ls "$next")" ]]; check "compile: next/ empty once every platform consumed" $?

fresh
noten 7 "NEW mac: Mac one. (#7)" "FIXED ios: iOS one. (#7)" "NEW: All. (#7)"
run "$compile" mac 26.2
file_is "$next/7.txt" "FIXED ios: iOS one. (#7)
NEW ios: All. (#7)"; check "compile: partial consumption of a multi-line file keeps the rest in order" $?

fresh
note 8 "NEW: Only section. (#8)"
run "$compile" mac 26.3
file_is "$repo/release-notes/mac/26.3.md" "## NEW
- Only section. (#8)"; check "compile: empty sections omitted, no stray blank lines" $?
note 9 "INTERNAL: Chore. (#9)"
run "$compile" ios 26.3
file_is "$repo/release-notes/ios/26.3.md" "## NEW
- Only section. (#8)

## INTERNAL
- Chore. (#9)"; check "compile: FIXED omitted between NEW and INTERNAL" $?

fresh
note 10 "NEW: Thing. (#10)"
mkdir -p "$repo/release-notes/mac"; echo old > "$repo/release-notes/mac/26.4.md"
run "$compile" mac 26.4; [[ $? -ne 0 ]] && out_has "already exist"; check "compile: existing output refused" $?
file_is "$repo/release-notes/mac/26.4.md" "old"; check "compile: existing output untouched" $?
file_is "$next/10.txt" "NEW: Thing. (#10)"; check "compile: existing output leaves notes untouched" $?

fresh
tag mac/26.1; tag mac/26.2
note 11 "FIXED: Defaulted. (#11)"
run "$compile" mac; rc=$?
[[ $rc -eq 0 ]] && out_is "$repo/release-notes/mac/26.3.md"; check "compile: version defaults from tags" $?
fresh
note 12 "FIXED: First. (#12)"
run "$compile" ios; out_is "$repo/release-notes/ios/26.1.md"; check "compile: version defaults to YY.1 with no tags" $?

fresh
note 13 "NEW: X. (#13)"
run "$compile" watch 26.1; [[ $? -ne 0 ]] && out_has "unknown platform"; check "compile: unknown platform refused" $?
run "$compile" mac 26; [[ $? -ne 0 ]] && out_has "version must be"; check "compile: bad version refused" $?
run "$compile" mac 26.1.0; [[ $? -ne 0 ]] && out_has "YY.N.P"; check "compile: patch 0 refused" $?
run "$compile" mac 26.1.2; [[ $? -eq 0 && -f "$repo/release-notes/mac/26.1.2.md" ]]; check "compile: a patch version YY.N.P" $?
note 13 "NEW: X. (#13)"
run "$compile"; [[ $? -ne 0 ]]; check "compile: missing platform refused" $?
note 14 "BOGUS: X. (#14)"
run "$compile" mac 26.1; [[ $? -ne 0 && ! -e "$repo/release-notes/mac/26.1.md" ]]; check "compile: unknown type errors, writes nothing" $?
printf 'not a note\n' > "$next/14.txt"
run "$compile" mac 26.1; [[ $? -ne 0 ]] && out_has "malformed"; check "compile: malformed line errors" $?
file_is "$next/13.txt" "NEW: X. (#13)"; check "compile: failure leaves other notes untouched" $?
printf 'new: lower\n' > "$next/14.txt"
run "$compile" mac 26.1; [[ $? -ne 0 ]] && out_has "malformed"; check "compile: lowercase type errors" $?
printf 'Fixed: styled\n' > "$next/14.txt"
run "$compile" mac 26.1; [[ $? -ne 0 ]] && out_has "malformed"; check "compile: 'Fixed:' style errors" $?
printf 'NEW macos: x\n' > "$next/14.txt"
run "$compile" mac 26.1; [[ $? -ne 0 && ! -e "$repo/release-notes/mac/26.1.md" ]] && out_has "unknown platform 'macos'"; check "compile: unknown platform in a fragment errors, writes nothing" $?
file_is "$next/13.txt" "NEW: X. (#13)"; check "compile: unknown platform leaves notes untouched" $?
printf 'NEW mac,watch: x\n' > "$next/14.txt"
run "$compile" mac 26.1; [[ $? -ne 0 ]] && out_has "unknown platform 'watch'"; check "compile: unknown platform in a list errors" $?
rm "$next/14.txt"
printf 'NEW mac: crlf one\r\nFIXED: crlf two\r\n' > "$next/15.txt"
run "$compile" mac 26.1; rc=$?
[[ $rc -eq 0 ]] && file_is "$repo/release-notes/mac/26.1.md" "## NEW
- X. (#13)
- crlf one

## FIXED
- crlf two"; check "compile: CRLF fragment handled" $?

# --- read.sh ---
fresh
mkdir -p "$repo/release-notes/mac"
cat > "$repo/release-notes/mac/26.1.md" << 'MD'
## NEW
- Browser tabs. (#255)
- Two refs. (#1, #2)
- No ref at all.

## FIXED
- Fix with hash. (9a876e1)
- Fix. (#3)
- Mixed. (#12, abc1234)
- Seen below. (see below)

## INTERNAL
- Chore. (#4)
MD
run "$read_sh" mac 26.1
out_is "## NEW
- Browser tabs.
- Two refs.
- No ref at all.

## FIXED
- Fix with hash.
- Fix.
- Mixed.
- Seen below. (see below)"; check "read: public = NEW + FIXED, refs stripped (issue, hash, mixed), other parens kept" $?
run "$read_sh" mac 26.1 private
cmp -s "$work/out" "$repo/release-notes/mac/26.1.md"; check "read: private prints the file as stored" $?
cat > "$repo/release-notes/mac/26.2.md" << 'MD'
## INTERNAL
- Chore. (#4)
MD
run "$read_sh" mac 26.2; rc=$?
[[ $rc -eq 0 && ! -s "$work/out" ]]; check "read: public with only INTERNAL prints nothing, succeeds" $?
cat > "$repo/release-notes/mac/26.3.md" << 'MD'
## FIXED
- Only fixed. (#5)

## INTERNAL
- Chore. (#4)
MD
run "$read_sh" mac 26.3
out_is "## FIXED
- Only fixed."; check "read: only FIXED present, no stray blank lines" $?
run "$read_sh" mac 26.9; [[ $? -ne 0 ]] && out_has "no release notes"; check "read: missing file errors" $?
run "$read_sh" ios 26.1; [[ $? -ne 0 ]] && out_has "no release notes"; check "read: other platform's version is not shared" $?
run "$read_sh" mac 26.1 public; [[ $? -ne 0 ]] && out_has "private"; check "read: bad third argument refused" $?
run "$read_sh" mac; [[ $? -ne 0 ]]; check "read: missing version refused" $?
run "$read_sh" watch 26.1; [[ $? -ne 0 ]] && out_has "unknown platform"; check "read: unknown platform refused" $?
run "$read_sh" mac ../../x; [[ $? -ne 0 ]] && out_has "version must be"; check "read: path-like version refused" $?
mkdir -p "$repo/release-notes/mac"; printf '## FIXED\n- Patched. (#5)\n' > "$repo/release-notes/mac/26.3.1.md"
run "$read_sh" mac 26.3.1; out_is "## FIXED
- Patched."; check "read: a patch version YY.N.P" $?
run "$read_sh" mac 26.3.1.1; [[ $? -ne 0 ]] && out_has "version must be"; check "read: four parts refused" $?

# --- history.sh (#1235): this release's public notes, then the same year's earlier ones ---
fresh
mkdir -p "$repo/release-notes/mac" "$repo/release-notes/ios"
mdnote() { printf '%s\n' "$3" > "$repo/release-notes/$1/$2.md"; } # mdnote <platform> <version> <content>
mdnote mac 25.9 $'## NEW\n- Last year. (#90)'
mdnote mac 26.1 $'## NEW\n- First thing. (#1)\n\n## FIXED\n- First fix. (#2)\n\n## INTERNAL\n- Secret one. (#3)'
mdnote mac 26.2 $'## INTERNAL\n- Secret two. (#4)'
mdnote mac 26.3 $'## FIXED\n- Third fix. (#5)'
mdnote mac 26.4 $'## NEW\n- Fourth thing. (#6)\n\n## INTERNAL\n- Secret four. (#7)'
mdnote mac 26.5 $'## NEW\n- Not yet. (#8)'
mdnote ios 26.2 $'## NEW\n- iOS only. (#9)'
run "$history_sh" mac 26.4
out_is "## NEW
- Fourth thing.

## Earlier in 26.x

### 26.3
#### Fixed
- Third fix.

### 26.1
#### New
- First thing.

#### Fixed
- First fix."; check "history: own notes, then the year's earlier releases newest first (INTERNAL-only, later, other year and platform left out)" $?
! out_has Secret && ! out_has '(#'; check "history: no INTERNAL text or issue refs" $?
run "$history_sh" mac 26.1
cmp -s "$work/out" <("$read_sh" mac 26.1); check "history: the year's first release embeds only its own notes" $?
run "$history_sh" mac 26.2
out_is "## Earlier in 26.x

### 26.1
#### New
- First thing.

#### Fixed
- First fix."; check "history: INTERNAL-only release shows only the earlier notes" $?
mdnote mac 27.1 $'## INTERNAL\n- Plumbing. (#10)'
run "$history_sh" mac 27.1; rc=$?
[[ $rc -eq 0 && ! -s "$work/out" ]]; check "history: nothing public prints nothing, succeeds" $?
run "$history_sh" mac 26.9; [[ $? -ne 0 ]] && out_has "no release notes"; check "history: missing file errors" $?
run "$history_sh" mac; [[ $? -ne 0 ]]; check "history: missing version refused" $?
run "$history_sh" watch 26.1; [[ $? -ne 0 ]] && out_has "unknown platform"; check "history: unknown platform refused" $?
run "$history_sh" mac ../../x; [[ $? -ne 0 ]] && out_has "version must be"; check "history: path-like version refused" $?
fresh
mkdir -p "$repo/release-notes/mac"
for v in 26.1 26.2 26.3 26.3.1 26.4 26.5 26.6 26.7 26.8 26.9 26.10; do mdnote mac "$v" "## FIXED
- Fix in $v."; done
run "$history_sh" mac 26.10
[[ "$(grep '^### ' "$work/out" | tr '\n' ' ')" == "### 26.9 ### 26.8 ### 26.7 ### 26.6 ### 26.5 " ]]
check "history: at most 5 earlier releases, in version order (26.10 after 26.9)" $?
run "$history_sh" mac 26.4
[[ "$(grep '^### ' "$work/out" | tr '\n' ' ')" == "### 26.3.1 ### 26.3 ### 26.2 ### 26.1 " ]]
check "history: a patch release sorts after its base" $?
mdnote mac 26.zz "## NEW
- Stray."
run "$history_sh" mac 26.2; rc=$?
[[ $rc -eq 0 ]] && out_has "### 26.1" && ! out_has Stray; check "history: a file not named like a version is ignored" $?

# --- strip-refs.sh ---
printf 'A thing. (#1)\nB. (#1, #22)\nC (not a ref)\nD (#5) mid\nE.  (#7)  \n' | "$scripts/release-notes/strip-refs.sh" > "$work/out"
out_is "A thing.
B.
C (not a ref)
D (#5) mid
E."; check "strip-refs: only trailing issue refs removed" $?
printf 'A. (9a876e1)\nB. (abc1234567890abcdef1234567890abcdef12345)\nC. (#12, abc1234)\nD. (abc123)\nE. (ABCDEF1)\nF. (deadbeef) mid\nG. (see below)\n' | "$scripts/release-notes/strip-refs.sh" > "$work/out"
out_is "A.
B.
C.
D. (abc123)
E. (ABCDEF1)
F. (deadbeef) mid
G. (see below)"; check "strip-refs: trailing 7-40 lowercase hex hashes (and mixed) removed, others kept" $?

# --- beta.sh (#1274): a beta's notes = every pending line for the platform, fragments untouched; NEW SINCE BETA k ---
beta_sh="$scripts/release-notes/beta.sh"
fresh
note 1 "NEW mac: Shiny. (#1)"; note 2 "FIXED: Broken. (#2)"; note 3 "INTERNAL: Tidy. (#3)"; note 4 "NEW ios: Phone. (#4)"
git -C "$repo" add -A; git -C "$repo" commit -q -m notes
run "$beta_sh" mac 26.3-beta.1; rc=$?
[[ $rc -eq 0 ]] && file_is "$repo/release-notes/mac/beta/26.3-beta.1.md" "## NEW
- Shiny. (#1)

## FIXED
- Broken. (#2)

## INTERNAL
- Tidy. (#3)"; check "beta: snapshot of the platform's pending lines in release-notes/<p>/beta/" $?
[[ -z "$(git -C "$repo" status --porcelain -- release-notes/next)" ]]; check "beta: fragments are not consumed" $?
[[ ! -e "$repo/release-notes/mac/26.3.md" ]]; check "beta: no stable notes file is written" $?
run "$beta_sh" mac 26.3-beta.1; [[ $? -ne 0 ]] && out_has "already exist"; check "beta: an existing snapshot is refused" $?
run "$beta_sh" mac 26.3; [[ $? -ne 0 ]] && out_has "YY.N-beta.K"; check "beta: a stable version is refused" $?
git -C "$repo" add -A; git -C "$repo" commit -q -m beta1
note 5 "FIXED mac: Another. (#5)"; note 6 "INTERNAL mac: Plumbing. (#6)"
run "$beta_sh" mac 26.3-beta.2; rc=$?
[[ $rc -eq 0 ]] && file_is "$repo/release-notes/mac/beta/26.3-beta.2.md" "## NEW SINCE BETA 1
- Another. (#5)

## NEW
- Shiny. (#1)

## FIXED
- Broken. (#2)
- Another. (#5)

## INTERNAL
- Tidy. (#3)
- Plumbing. (#6)"; check "beta: lines new since the previous beta (public only) lead" $?
run "$read_sh" mac 26.3-beta.2
out_is "## NEW SINCE BETA 1
- Another.

## NEW
- Shiny.

## FIXED
- Broken.
- Another."; check "read: a beta's public text keeps NEW SINCE, no INTERNAL, no refs" $?
rm "$next/5.txt"; git -C "$repo" add -A; git -C "$repo" commit -q -m beta2
run "$beta_sh" mac 26.3-beta.4; rc=$?
[[ $rc -eq 0 ]] && ! grep -q "SINCE" "$repo/release-notes/mac/beta/26.3-beta.4.md"
check "beta: nothing new since the newest earlier beta (2, beta 3 skipped) = no NEW SINCE section" $?
run "$beta_sh" ios 26.1-beta.1; rc=$?
[[ $rc -eq 0 ]] && file_is "$repo/release-notes/ios/beta/26.1-beta.1.md" "## NEW
- Phone. (#4)

## FIXED
- Broken. (#2)

## INTERNAL
- Tidy. (#3)"; check "beta: per platform" $?
fresh
run "$beta_sh" mac 26.3-beta.1; [[ $? -ne 0 ]] && out_has "no pending release notes"; check "beta: nothing pending is refused" $?
run "$read_sh" mac 26.3-beta.9; [[ $? -ne 0 ]] && out_has "no release notes"; check "read: a missing beta snapshot is refused" $?

# --- compile.sh --at <rev> (#1274, a promoted beta): only lines present at that commit are consumed ---
fresh
note 1 "NEW: At beta. (#1)"; noten 2 "FIXED mac: Kept fix. (#2)"
git -C "$repo" add -A; git -C "$repo" commit -q -m beta; at=$(git -C "$repo" rev-parse HEAD)
noten 2 "FIXED mac: Kept fix. (#2)" "NEW mac: Later line. (#7)"; note 3 "NEW: Later file. (#3)"
printf 'NEW mac: At beta. (#1)\n' > "$next/1.txt" # (iOS compiled the line since: its platform list changed)
git -C "$repo" add -A; git -C "$repo" commit -q -m later
run "$compile" mac 26.3 --at "$at"; rc=$?
[[ $rc -eq 0 ]] && file_is "$repo/release-notes/mac/26.3.md" "## NEW
- At beta. (#1)

## FIXED
- Kept fix. (#2)"; check "compile --at: only the lines present at the commit (by type and text)" $?
[[ ! -e "$next/1.txt" ]] && file_is "$next/2.txt" "NEW mac: Later line. (#7)" && file_is "$next/3.txt" "NEW: Later file. (#3)"
check "compile --at: later lines and files stay pending" $?
git -C "$repo" checkout -q -- release-notes; rm -f "$repo/release-notes/mac/26.3.md"
run "$compile" mac 26.3 --at nosuchrev; [[ $? -ne 0 ]] && out_has "nosuchrev"; check "compile --at: an unknown commit is refused" $?
fresh
note 3 "NEW: Later file. (#3)"; git -C "$repo" add -A; git -C "$repo" commit -q -m later
run "$compile" mac 26.3 --at "$(git -C "$repo" rev-parse HEAD^)"; [[ $? -ne 0 ]] && out_has "no pending release notes"
check "compile --at: nothing present at the commit is refused" $?

# --- end to end: create -> compile -> read ---
fresh
"$create" NEW --platform mac "Shiny" 77 > /dev/null; "$create" FIXED "Broken" 78 > /dev/null; "$create" INTERNAL "Tidy" 79 > /dev/null
"$compile" mac > /dev/null; run "$read_sh" mac 26.1
out_is "## NEW
- Shiny.

## FIXED
- Broken."; check "e2e: create, compile, read public" $?

# --- check.sh: shipped code needs a fragment listing its platforms (#1237) ---
check_sh="$scripts/release-notes/check.sh"
# change <path>...: writes each path (dirs created) and commits them all; `commit` takes an optional trailer.
change() {
  local p
  for p in "$@"; do mkdir -p "$repo/$(dirname "$p")"; echo "$RANDOM" >> "$repo/$p"; done
  git -C "$repo" add -A; git -C "$repo" commit -q -m change
}
based() { fresh; tag base; }   # a fresh repo whose first commit is the base
chk() { run env -u NO_RELEASE_NOTE "$check_sh" --base base "$@"; }

based; change apps/mac/Sources/A.swift
chk; [[ $? -eq 1 ]] && out_has "mac"; check "check: Mac app code without a fragment fails, naming mac" $?
based; change apps/mac/Sources/A.swift; note 1 "NEW mac: Thing. (#1)"; change
chk; check "check: Mac app code with a mac fragment passes" $?
based; change apps/mac/Sources/A.swift; note 1 "NEW ios: Thing. (#1)"; change
chk; [[ $? -eq 1 ]] && out_has "mac"; check "check: wrong platform fails" $?
based; change apps/ios/Sources/A.swift
chk; [[ $? -eq 1 ]] && out_has "ios" && ! out_has "mac"; check "check: iOS app code needs ios only" $?
based; change apps/ios/Sources/A.swift; note 1 "FIXED ios: Thing. (#1)"; change
chk; check "check: iOS app code with an ios fragment passes" $?
for p in helpers/browser-host/src/a.cc helpers/issue-section/a.js helpers/chromium-extension/a.js helpers/safari-extension/a.js packages/PercolatorCore/Sources/PercolatorCore/A.swift \
  packages/PercolatorSlots/Sources/Slots/A.swift apps/mac/MenuBar/A.swift; do
  based; change "$p"; chk; [[ $? -eq 1 ]] && out_has "mac" && ! out_has "ios"; check "check: $p needs mac" $?
done
for pkg in PercolatorProtocol PercolatorClient PercolatorUI; do
  based; change "packages/$pkg/Sources/$pkg/A.swift"; note 1 "NEW mac: Thing. (#1)"; change
  chk; [[ $? -eq 1 ]] && out_has "ios"; check "check: $pkg needs ios too" $?
done
based; change packages/PercolatorUI/Sources/PercolatorUI/A.swift; note 1 "NEW mac,ios: Thing. (#1)"; change
chk; check "check: shared package with a mac,ios fragment passes" $?
based; change packages/PercolatorClient/Sources/PercolatorClient/A.swift; note 1 "INTERNAL: Thing. (#1)"; change
chk; check "check: a fragment without a platform list covers every platform" $?
based; change apps/mac/Sources/A.swift apps/ios/Sources/B.swift; noten 1 "NEW mac: A. (#1)" "FIXED ios: B. (#1)"; change
chk; check "check: one fragment's lines together cover both platforms" $?
based; change packages/PercolatorCore/Tests/PercolatorCoreTests/A.swift apps/mac/Tests/A.swift apps/mac/UITests/A.swift \
  apps/ios/Tests/A.swift apps/ios/UITests/A.swift helpers/browser-host/tests/a.cc helpers/issue-section/tests/a.swift helpers/chromium-extension/tests/a.swift helpers/safari-extension/tests/a.swift packages/PercolatorUI/Tests/T/A.swift
chk; check "check: tests-only passes" $?
based; change docs/a.md scripts/a.sh website/a.astro apps/mac/AGENTS.md packages/PercolatorCore/Sources/PercolatorCore/Git/AGENTS.md \
  apps/mac/CLAUDE.md tools/ProjectFormatCheck/Sources/A.swift .github/workflows/a.yml README.md
chk; check "check: docs, scripts, website, tools only passes" $?
based; change apps/mac/Percolator.xcodeproj/project.pbxproj apps/mac/Config/Percolator.xcconfig \
  packages/PercolatorCore/Package.swift packages/PercolatorCore/Package.resolved
chk; check "check: project settings only passes" $?
based; change apps/mac/Sources/A.swift
NO_RELEASE_NOTE=1 run "$check_sh" --base base; [[ $? -eq 0 ]] && out_has "skipped"; check "check: NO_RELEASE_NOTE=1 skips" $?
based; mkdir -p "$repo/apps/mac/Sources"; echo x > "$repo/apps/mac/Sources/A.swift"; git -C "$repo" add -A
git -C "$repo" commit -q -m "refactor: x" -m "No-Release-Note: refactor only"
change apps/mac/Sources/B.swift
chk; [[ $? -eq 0 ]] && out_has "refactor only"; check "check: a No-Release-Note trailer in the range skips" $?
based; change apps/mac/Sources/A.swift; git -C "$repo" commit -q --allow-empty -m "x" -m "No-Release-Note:"
chk; [[ $? -eq 1 ]]; check "check: an empty No-Release-Note trailer does not skip" $?
based; note 1 "NEW mac: Old. (#1)"; change; tag -f base > /dev/null; rm "$next/1.txt"; change apps/mac/Sources/A.swift
chk; [[ $? -eq 1 ]]; check "check: a deleted fragment (a release compile) is not a note" $?
based; note 1 "NEW ios: Old. (#1)"; change; tag -f base > /dev/null; note 1 "NEW mac,ios: Old. (#1, #2)"; change apps/mac/Sources/A.swift
chk; check "check: a fragment line edited to add a platform counts" $?
based; change apps/mac/Sources/A.swift; note 1 "Fixed: old style"; change
chk; [[ $? -eq 2 ]] && out_has "malformed"; check "check: a malformed added fragment line errors" $?
based; change apps/mac/Sources/A.swift
run env -u NO_RELEASE_NOTE "$check_sh" --base nope; [[ $? -eq 2 ]]; check "check: unknown base -> exit 2" $?
run env -u NO_RELEASE_NOTE "$check_sh" --bogus; [[ $? -eq 2 ]]; check "check: unknown option -> exit 2" $?
based
chk; check "check: nothing changed passes" $?
based; git -C "$repo" switch -q -c side; change apps/mac/Sources/A.swift; git -C "$repo" switch -q -
change apps/ios/Sources/B.swift; git -C "$repo" switch -q side
run env -u NO_RELEASE_NOTE "$check_sh" --base "$(git -C "$repo" rev-parse '@{-1}')"; [[ $? -eq 1 ]] && out_has "mac" && ! out_has "ios"
check "check: compares against the merge-base (base's own new commits ignored)" $?

# --- this checkout's pending fragments parse (a malformed one stops a release, #1191); none pending is fine ---
fragments_parse() { # fragments_parse <release root>: every line of every next/*.txt, through compile's own parser
  (
    export PERCOLATOR_RELEASE_ROOT=$1
    # shellcheck source=../release-notes/lib.sh
    source "$scripts/release-notes/lib.sh"
    for f in "$1"/release-notes/next/*.txt; do
      [[ -e "$f" ]] || continue
      while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" ]] || parse_fragment_line "$line" "$f"
      done < "$f"
    done
  ) > "$work/out" 2>&1
}
fragments_parse "$here/../.."; check "every fragment in release-notes/next parses" $?
fresh
note bad "Fixed: an old-style line (#1)"
! fragments_parse "$repo" && out_has "malformed line"; check "the fragment check catches a malformed line" $?
fresh
fragments_parse "$repo"; check "the fragment check passes with nothing pending" $?

echo
if ((failures)); then echo "$failures failed"; exit 1; fi
echo "all passed"
