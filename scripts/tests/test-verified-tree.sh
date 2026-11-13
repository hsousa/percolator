#!/usr/bin/env bash
# Tests for scripts/verified-tree.sh (the tree /ptr:issue verified green, honoured by /ptr:done) in a throwaway git repo.
# Run: scripts/tests/test-verified-tree.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
script="$here/../verified-tree.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
failures=0

check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out"; fi
}
vt() { (cd "${dir:-$repo}" && "$script" "$@") > "$work/out" 2>&1; rc=$?; }

repo="$work/repo"
mkdir -p "$repo/src" "$repo/release-notes/next"
git -C "$repo" init -q -b main
git -C "$repo" config user.name t; git -C "$repo" config user.email t@t
echo one > "$repo/src/a.swift"
printf '.build/\n' > "$repo/.gitignore"
git -C "$repo" add -A; git -C "$repo" commit -qm base
git -C "$repo" update-ref refs/remotes/origin/main HEAD
base=$(git -C "$repo" rev-parse HEAD)
git -C "$repo" switch -qc claude/1-x
echo two > "$repo/src/a.swift"

vt check
check "no record: check exits 1" $([[ $rc -eq 1 ]]; echo $?)
vt base
check "no record: base exits 1" $([[ $rc -eq 1 ]]; echo $?)

vt record
check "record exits 0" $rc
[[ -z "$(git -C "$repo" status --porcelain)" || "$(git -C "$repo" status --porcelain)" == " M src/a.swift" ]]
check "record leaves the worktree and index alone" $?
vt check
check "check right after record (uncommitted edit included) exits 0" $rc
vt base
[[ $rc -eq 0 && "$(cat "$work/out")" == "$base" ]]; check "base prints the merge-base with origin/main at record time" $?

echo three > "$repo/src/a.swift"
vt check
check "an edit invalidates it" $([[ $rc -eq 1 ]]; echo $?)
echo two > "$repo/src/a.swift"
vt check
check "reverting the edit matches again (content, not mtime)" $rc

echo new > "$repo/src/b.swift"
vt check
check "an untracked file invalidates it" $([[ $rc -eq 1 ]]; echo $?)
rm "$repo/src/b.swift"

mkdir -p "$repo/.build"; echo junk > "$repo/.build/x"
vt check
check "ignored files (build products) don't count" $rc

echo "note (#1)" > "$repo/release-notes/next/1.txt"
vt check
check "a release-note fragment doesn't count" $rc

git -C "$repo" add -A; git -C "$repo" commit -qm work
vt check
check "committing the verified tree still matches" $rc
git -C "$repo" reset -q --soft "$base"; git -C "$repo" commit -qm squashed
vt check
check "after a squash, still matches" $rc

git -C "$repo" rm -q src/a.swift
vt check
check "a staged deletion invalidates it" $([[ $rc -eq 1 ]]; echo $?)
git -C "$repo" reset -q --hard HEAD

# Per worktree: another worktree of the same repo, same content, has no record.
git -C "$repo" worktree add -q "$work/wt" HEAD 2> /dev/null
dir="$work/wt" vt check
check "another worktree has its own (absent) record" $([[ $rc -eq 1 ]]; echo $?)
vt check
check "this worktree's record is untouched" $rc

# A failing hash (git add refuses an unreadable file) must fail loudly, never store or match a partial record.
echo secret > "$repo/src/locked.swift"; chmod 000 "$repo/src/locked.swift"
cp "$(git -C "$repo" rev-parse --path-format=absolute --git-path ptr-verified)" "$work/record-before"
vt record
check "record: a failing hash exits nonzero" $([[ $rc -ne 0 ]]; echo $?)
cmp -s "$work/record-before" "$(git -C "$repo" rev-parse --path-format=absolute --git-path ptr-verified)"; check "record: a failing hash keeps the old record" $?
vt check
check "check: a failing hash exits 2, not a match" $([[ $rc -eq 2 ]]; echo $?)
chmod 600 "$repo/src/locked.swift"; rm "$repo/src/locked.swift"
leftover=$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'verified-tree.*' -newer "$work/record-before" 2> /dev/null)
[[ -z "$leftover" ]]; check "no scratch index left behind" $?

vt bogus
check "unknown command exits 2" $([[ $rc -eq 2 ]]; echo $?)

echo "verified-tree: $failures failures"
[[ $failures -eq 0 ]]
