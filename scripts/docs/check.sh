#!/usr/bin/env bash
# Docs check (#1413; /ptr:done and .github/workflows/docs.yml): the user docs at website/src/content/docs/docs/ stay
# current. Each page's frontmatter lists `covers:`, repo path patterns (bash `[[ path == pattern ]]`: `*` crosses `/`)
# for the code it describes; `covers: []` = none.
#   1. Stale: merge-base(<base>, HEAD)..HEAD changes a path a page covers without changing that page. Not counted: tests
#      (*/Tests/*, */UITests/*), AGENTS.md/CLAUDE.md, the docs pages themselves.
#      Skip: a `No-Docs-Update: <reason>` trailer on a commit waives the paths THAT commit changes (nothing a reader
#      would notice); a path another commit of the range also changes still counts.
#   2. Dead: a pattern that matches no file at HEAD (a rename or removal left it behind). Never skipped.
# Committed state only (HEAD), never the working tree.
#
# Usage: scripts/docs/check.sh [--base <ref>]   (default origin/main)
# Exit 0 = current; 1 = a stale page or a dead pattern (named); 2 = bad input (unreadable page, bad covers, bad ref).
set -uo pipefail

die() { echo "docs check: $*" >&2; exit 2; }

base=origin/main
while (($#)); do
  case "$1" in
    --base) [[ $# -ge 2 ]] || die "--base needs a ref"; base=$2; shift ;;
    -h | --help) sed -n '2,15s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) die "unknown argument '$1' (usage: check.sh [--base <ref>])" ;;
  esac
  shift
done

root=${PERCOLATOR_DOCS_ROOT:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." &> /dev/null && pwd)}
docs=website/src/content/docs/docs
g() { git -C "$root" "$@"; }
g rev-parse --verify -q "$base^{commit}" > /dev/null || die "unknown base '$base'"
mb=$(g merge-base "$base" HEAD) || die "no merge-base between '$base' and HEAD"

# covers_of <page>: its `covers` patterns, one per line (none for `covers: []`); exit 2 on a missing or malformed list.
covers_of() {
  local text line in_front=0 seen=0 listing=0 value
  text=$(g show "HEAD:$1") || die "can't read $1"
  while IFS= read -r line; do
    line=${line%$'\r'}
    if [[ $in_front -eq 0 ]]; then
      [[ "$line" == '---' ]] || die "$1: no frontmatter"
      in_front=1; continue
    fi
    [[ "$line" == '---' ]] && break
    if [[ $listing -eq 1 ]]; then
      if [[ "$line" =~ ^[[:space:]]+-[[:space:]]+(.+)$ ]]; then
        value=${BASH_REMATCH[1]%"${BASH_REMATCH[1]##*[![:space:]]}"}
        [[ "$value" =~ ^\'(.*)\'$ || "$value" =~ ^\"(.*)\"$ ]] && value=${BASH_REMATCH[1]}
        [[ -n "$value" ]] || die "$1: empty covers entry"
        printf '%s\n' "$value"; continue
      fi
      listing=0
    fi
    case "$line" in
      'covers: []') seen=1 ;;
      'covers:') seen=1 listing=1 ;;
      covers:*) die "$1: covers must be a list ('covers:' then '  - <pattern>' lines, or 'covers: []')" ;;
    esac
  done <<< "$text"
  [[ $seen -eq 1 ]] || die "$1: no covers list in the frontmatter (use 'covers: []' when it describes no code)"
}

pages=$(g ls-tree -r --name-only HEAD -- "$docs") || die "git ls-tree failed"
files=$(g ls-tree -r --name-only HEAD) || die "git ls-tree failed"
changed=$(g diff --no-renames --name-only "$mb" HEAD) || die "git diff failed"

counted() { # counted <path>: whether a changed path can make a page stale
  case "$1" in
    */Tests/* | */UITests/* | AGENTS.md | CLAUDE.md | */AGENTS.md | */CLAUDE.md | "$docs"/*) return 1 ;;
  esac
}

# A `No-Docs-Update:` trailer waives only the paths its own commit changes: `unwaived` = paths changed by any commit
# without one; `reason` = the first trailer seen.
unwaived= reason=
commits=$(g rev-list --first-parent "$mb..HEAD") || die "git rev-list failed"
while IFS= read -r c; do
  [[ -n "$c" ]] || continue
  r=$(g log -1 --format='%(trailers:key=No-Docs-Update,valueonly,unfold)' "$c" | grep -m1 '[^[:space:]]') || r=
  if [[ -n "$r" ]]; then
    [[ -n "$reason" ]] || reason=${r#"${r%%[![:space:]]*}"}
  else
    unwaived+=$(g diff-tree -r -m --first-parent --no-renames --no-commit-id --name-only "$c")$'\n' || die "git diff-tree failed"
  fi
done <<< "$commits"

dead=() stale=() covered=0 waived=0
while IFS= read -r page; do
  case "$page" in *.md | *.mdx) ;; *) continue ;; esac
  patterns=$(covers_of "$page") || exit 2
  [[ -n "$patterns" ]] || continue
  page_changed=0 page_stale=0
  grep -qxF -- "$page" <<< "$changed" && page_changed=1
  while IFS= read -r pattern; do
    hit=0
    while IFS= read -r f; do
      # shellcheck disable=SC2053 # the pattern is a glob on purpose
      if [[ "$f" == $pattern ]]; then hit=1; break; fi
    done <<< "$files"
    [[ $hit -eq 1 ]] || dead+=("${page#"$docs"/}: '$pattern' matches no file")
    [[ $page_stale -eq 1 ]] && continue
    while IFS= read -r f; do
      [[ -n "$f" ]] && counted "$f" || continue
      # shellcheck disable=SC2053
      [[ "$f" == $pattern ]] || continue
      covered=1
      [[ $page_changed -eq 0 ]] || break
      if grep -qxF -- "$f" <<< "$unwaived"; then stale+=("${page#"$docs"/}: $f changed"); page_stale=1; break; fi
      waived=1
    done <<< "$changed"
  done <<< "$patterns"
done <<< "$pages"

status=0
if [[ ${#dead[@]} -gt 0 ]]; then
  echo "docs check: covers patterns that match nothing (fix the pattern in the page's frontmatter):"
  printf '  %s\n' "${dead[@]}"
  status=1
fi
if [[ ${#stale[@]} -gt 0 ]]; then
  echo "docs check: code a docs page describes changed without the page ($docs/):"
  printf '  %s\n' "${stale[@]}"
  echo "Update the page in this branch. Nothing a reader would notice: a \`No-Docs-Update: <reason>\` commit trailer."
  status=1
fi
[[ $status -eq 0 ]] || exit 1
if [[ $waived -eq 1 ]]; then echo "docs check: skipped (No-Docs-Update: $reason)"; exit 0; fi
if [[ $covered -eq 0 ]]; then echo "docs check: no covered code changed"; exit 0; fi
echo "docs check: up to date"
