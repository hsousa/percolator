#!/usr/bin/env bash
# Tests scripts/dco-check.sh (#1189) against throwaway repos. Run: scripts/tests/test-dco-check.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
dco="$here/../dco-check.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
check() {
  if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); fi
}

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
repo="$work/repo"
git init -q -b main "$repo"
g() { git -C "$repo" "$@"; }
run() { (cd "$repo" && "$dco" "$@"); }
g config user.name "Ada Lovelace"
g config user.email "ada@example.com"
commit() { # commit <file> <message> [author]
  echo "$1" >> "$repo/$1"
  g add "$1"
  if [[ $# -ge 3 ]]; then g commit -q --author "$3" -m "$2"; else g commit -q -m "$2"; fi
  g rev-parse HEAD
}
signed="Signed-off-by: Ada Lovelace <ada@example.com>"

base=$(commit a "chore: base")

# All signed by their author: exit 0, quiet about commits.
commit b "feat: one

$signed" > /dev/null
head=$(commit c "fix: two

Body text.

$signed")
out=$(run "$base" "$head" 2>&1)
check "all signed: exit 0" '[[ $? -eq 0 ]]'
check "all signed: says how many" '[[ "$out" == *"2 commits signed off"* ]]'

# Empty range: exit 0.
run "$head" "$head" > /dev/null 2>&1
check "empty range: exit 0" '[[ $? -eq 0 ]]'

# One unsigned: exit 1, names it, not the signed ones.
unsigned=$(commit d "feat: forgot the sign-off")
out=$(run "$base" "$unsigned" 2>&1)
check "unsigned: exit 1" '[[ $? -eq 1 ]]'
check "unsigned: names the commit" '[[ "$out" == *"${unsigned:0:12}"*"feat: forgot the sign-off"* ]]'
check "unsigned: not the signed ones" '[[ "$out" != *"fix: two"* ]]'
check "unsigned: says how to fix" '[[ "$out" == *"git commit -s"* || "$out" == *"--signoff"* ]]'

# Sign-off by someone else than the author: fails.
g reset -q --hard "$head"
other=$(commit e "feat: someone else signed

Signed-off-by: Charles Babbage <cb@example.com>")
run "$head" "$other" > /dev/null 2>&1
check "other signer: exit 1" '[[ $? -eq 1 ]]'

# The trailer must be a trailer: mentioned mid-body only, it fails.
g reset -q --hard "$head"
mid=$(commit f "feat: mid-body

$signed

More text after it.")
run "$head" "$mid" > /dev/null 2>&1
check "sign-off not in trailers: exit 1" '[[ $? -eq 1 ]]'

# Author email matches case-insensitively; extra trailers are fine.
g reset -q --hard "$head"
cased=$(commit g "feat: cased

Co-authored-by: Someone <s@example.com>
Signed-off-by: Ada Lovelace <ADA@Example.com>")
run "$head" "$cased" > /dev/null 2>&1
check "email case + other trailers: exit 0" '[[ $? -eq 0 ]]'

# Another author who signed with their own identity: passes.
g reset -q --hard "$head"
theirs=$(commit h "feat: from a contributor

Signed-off-by: Grace Hopper <grace@example.com>" "Grace Hopper <grace@example.com>")
run "$head" "$theirs" > /dev/null 2>&1
check "contributor's own sign-off: exit 0" '[[ $? -eq 0 ]]'

# GitHub App bots (Dependabot security PRs) sign off with another address than their author one: exempt.
g reset -q --hard "$head"
bot=$(commit i "build(deps): bump x

Signed-off-by: dependabot[bot] <support@github.com>" "dependabot[bot] <49699333+dependabot[bot]@users.noreply.github.com>")
out=$(run "$head" "$bot" 2>&1)
check "bot author: exit 0" '[[ $? -eq 0 ]]'
check "bot author: says it skipped" '[[ "$out" == *"1 bot commit skipped"* ]]'
g reset -q --hard "$head"
fake=$(commit j "feat: pretends" "Mallory <dependabot[bot]@example.com>")
run "$head" "$fake" > /dev/null 2>&1
check "bot-looking address elsewhere: exit 1" '[[ $? -eq 1 ]]'

# Merge commits are skipped (GitHub's "update branch" merges carry no sign-off); their parents are checked.
g reset -q --hard "$head"
g switch -q -c side "$base"
commit s "feat: side

$signed" > /dev/null
g switch -q main
g merge -q --no-ff --no-edit side
merge=$(g rev-parse HEAD)
run "$base" "$merge" > /dev/null 2>&1
check "merge commit skipped: exit 0" '[[ $? -eq 0 ]]'
g switch -q side
commit t "feat: side unsigned" > /dev/null
g switch -q main
g merge -q --no-ff --no-edit side
run "$base" "$(g rev-parse HEAD)" > /dev/null 2>&1
check "unsigned commit behind a merge: exit 1" '[[ $? -eq 1 ]]'

# Bad input: exit 2, never 0 or 1.
run "$base" 0000000000000000000000000000000000000000 > /dev/null 2>&1
check "unknown head: exit 2" '[[ $? -eq 2 ]]'
run "$base" > /dev/null 2>&1
check "missing argument: exit 2" '[[ $? -eq 2 ]]'

((failures == 0)) && echo "all passed" || { echo "$failures failed"; exit 1; }
