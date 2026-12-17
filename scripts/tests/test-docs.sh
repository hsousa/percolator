#!/usr/bin/env bash
# Tests for scripts/docs/check.sh (#1413): a branch that changes code a docs page `covers` changes the page too.
# Throwaway git repos. Run: scripts/tests/test-docs.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
check_sh="$here/../docs/check.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
repo="$work/repo"
docs="$repo/website/src/content/docs/docs"
export PERCOLATOR_DOCS_ROOT="$repo"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out"; fi
}
run() { "$@" > "$work/out" 2>&1; rc=$?; }
out_has() { grep -qF -- "$1" "$work/out"; }
g() { git -C "$repo" "$@"; }
commit() { g add -A; g commit -q -m "${1:-change}"; }
page() { # page <file under docs/> <covers lines...>: a page whose frontmatter lists the given `covers` block lines
  local file="$docs/$1"; shift
  mkdir -p "$(dirname "$file")"
  { printf -- '---\ntitle: T\ndescription: D\n'; printf '%s\n' "$@"; printf -- '---\n\nBody.\n'; } > "$file"
}
edit() { echo "x$RANDOM" >> "$repo/$1"; }

# fresh: a repo with code, two pages and a `base` branch at the first commit; HEAD on a work branch.
fresh() {
  rm -rf "$repo"; mkdir -p "$repo/app/Sessions" "$repo/app/Tests" "$repo/app/Push"
  echo a > "$repo/app/Sessions/Session.swift"; echo b > "$repo/app/Push/Push.swift"
  echo t > "$repo/app/Tests/SessionTests.swift"; echo r > "$repo/README.md"
  page guides/sessions.md 'covers:' '  - app/Sessions/*' "  - 'app/Push/Push.swift'"
  page index.md 'covers: []'
  g init -q -b main; g config user.name t; g config user.email t@t
  commit init; g branch base; g switch -q -c work
}
chk() { run "$check_sh" --base base "$@"; }

fresh; chk
[[ $rc -eq 0 ]] && out_has "no covered code changed"; check "nothing changed passes" $?

fresh; edit README.md; commit; chk
[[ $rc -eq 0 ]]; check "an uncovered change passes" $?

fresh; edit app/Sessions/Session.swift; commit; chk
[[ $rc -eq 1 ]] && out_has "guides/sessions.md" && out_has "app/Sessions/Session.swift"
check "covered code changed without its page fails, naming the page and the path" $?

fresh; edit app/Push/Push.swift; commit; chk
[[ $rc -eq 1 ]] && out_has "guides/sessions.md"; check "a quoted exact-path pattern matches" $?

fresh; mkdir -p "$repo/app/Sessions/Deep"; echo d > "$repo/app/Sessions/Deep/Row.swift"; commit; chk
[[ $rc -eq 1 ]]; check "* crosses folders: a new file deep under a covered folder counts" $?

fresh; edit app/Sessions/Session.swift; commit; edit website/src/content/docs/docs/guides/sessions.md; commit; chk
[[ $rc -eq 0 ]] && out_has "up to date"; check "covered code changed with its page edited (any commit in the range) passes" $?

fresh; edit app/Tests/SessionTests.swift; page guides/sessions.md 'covers:' '  - app/*'; commit; chk
[[ $rc -eq 0 ]]; check "tests never count as covered code" $?

fresh; edit app/Sessions/Session.swift; g add -A; g commit -q -m "refactor: rename" -m "No-Docs-Update: internal rename"; chk
[[ $rc -eq 0 ]] && out_has "skipped (No-Docs-Update: internal rename)"; check "a No-Docs-Update trailer skips the stale check" $?

fresh; edit app/Sessions/Session.swift; g add -A; g commit -q -m "refactor: rename" -m "No-Docs-Update: internal rename"
edit app/Push/Push.swift; commit "feat: visible push change"; chk
[[ $rc -eq 1 ]] && out_has "app/Push/Push.swift" && ! out_has "app/Sessions/Session.swift"
check "a trailer waives only its own commit's paths, never another commit's in the range" $?

fresh; edit app/Sessions/Session.swift; g add -A; g commit -q -m "refactor: one" -m "No-Docs-Update: rename"
edit app/Sessions/Session.swift; commit "feat: visible"; chk
[[ $rc -eq 1 ]]; check "a path changed again by an unwaived commit still counts" $?

fresh; edit app/Sessions/Session.swift; commit; edit README.md; commit; chk
[[ $rc -eq 1 ]]; check "covered code changed in an earlier commit of the range still counts" $?

fresh; g rm -q app/Push/Push.swift; commit; chk
[[ $rc -eq 1 ]] && out_has "app/Push/Push.swift" && out_has "matches no file"
check "a covers pattern that no longer matches any file fails (a rename or removal left it dead)" $?

fresh; g rm -q app/Push/Push.swift; g commit -q -m rm -m "No-Docs-Update: gone"; chk
[[ $rc -eq 1 ]] && out_has "matches no file"; check "a dead pattern fails even with a No-Docs-Update trailer" $?

fresh; page guides/bad.md 'title2: x'; commit; chk
[[ $rc -eq 2 ]] && out_has "guides/bad.md" && out_has "covers"; check "a page without covers -> exit 2" $?

fresh; page guides/bad.md 'covers: app/*'; commit; chk
[[ $rc -eq 2 ]] && out_has "guides/bad.md"; check "a covers value that is not a list -> exit 2" $?

fresh; page guides/new.mdx 'covers:' '  - README.md'; commit; g branch -f base; edit README.md; commit; chk
[[ $rc -eq 1 ]] && out_has "guides/new.mdx" && ! out_has "guides/sessions.md:"
check ".mdx pages are read too; only the stale page is named" $?

fresh; edit app/Sessions/Session.swift; commit; edit website/src/content/docs/docs/guides/sessions.md; chk
[[ $rc -eq 1 ]]; check "only committed changes count (a working-tree edit of the page doesn't)" $?

fresh; run "$check_sh" --base nope; [[ $rc -eq 2 ]]; check "unknown base -> exit 2" $?
fresh; run "$check_sh" --bogus; [[ $rc -eq 2 ]]; check "unknown option -> exit 2" $?

# The real pages pass their own pattern check (every pattern matches a file in this checkout).
run env -u PERCOLATOR_DOCS_ROOT "$check_sh" --base HEAD
[[ $rc -eq 0 ]]; check "this checkout's pages: every covers pattern matches a file" $?

# The landing page's index links every page (it's the reader's map; Starlight's sidebar autogenerates, the index doesn't).
real_docs="$here/../../website/src/content/docs/docs"
: > "$work/out"
for page in "$real_docs"/*.md "$real_docs"/*/*.md "$real_docs"/*/*.mdx; do
  [[ -f "$page" && "$page" != "$real_docs/index.md" ]] || continue
  slug=${page#"$real_docs"/}; slug=${slug%.*}
  grep -qF "(/percolator/docs/$slug/)" "$real_docs/index.md" || echo "index.md doesn't link $slug" >> "$work/out"
done
[[ ! -s "$work/out" ]]; check "the docs landing page links every page" $?

echo
if [[ $failures -eq 0 ]]; then echo "all docs check tests passed"; else echo "$failures docs check test(s) failed"; exit 1; fi
