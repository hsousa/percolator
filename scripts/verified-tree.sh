#!/usr/bin/env bash
# The working tree /ptr:issue verified green, so queue-verify.sh in a session (/ptr:done) skips re-verifying it (#604).
#
# Usage:
#   scripts/verified-tree.sh record   store this worktree's tree (tracked + untracked, not ignored) and its merge-base
#                                     with origin/main
#   scripts/verified-tree.sh check    exit 0 when the tree still matches the record, else 1
#   scripts/verified-tree.sh base     print the recorded merge-base (exit 1 without a record)
#
# The tree is content-addressed (a `git write-tree` of a scratch index), so committing or squashing it keeps the match;
# any edit, new or deleted file breaks it. `release-notes/` is left out: /ptr:done adds the fragment after verify.
# Record: `$(git rev-parse --git-path ptr-verified)`, per worktree, outside the tree. Exit 2: usage error, or hashing or
# the merge-base failed (never a partial record or a false match).
set -euo pipefail

[[ $# -eq 1 ]] || { echo "usage: verified-tree.sh record|check|base" >&2; exit 2; }
root=$(git rev-parse --show-toplevel)
record=$(git -C "$root" rev-parse --path-format=absolute --git-path ptr-verified)

# Prints the tree hash; any failing git step fails it (bash 3.2: `$(…)` doesn't inherit errexit, so chained by hand).
tree() {
  local index rc=0 hash=""
  index=$(mktemp "${TMPDIR:-/tmp}/verified-tree.XXXXXX") || return
  # Seeded from the real index: its stat cache spares rehashing unchanged files.
  cp "$(git -C "$root" rev-parse --path-format=absolute --git-path index)" "$index" 2> /dev/null || rm -f "$index"
  GIT_INDEX_FILE="$index" git -C "$root" add -A \
    && GIT_INDEX_FILE="$index" git -C "$root" rm -r -q --cached --ignore-unmatch -- release-notes \
    && hash=$(GIT_INDEX_FILE="$index" git -C "$root" write-tree) || rc=$?
  rm -f "$index"
  [[ $rc -eq 0 && -n "$hash" ]] || return 1
  echo "$hash"
}
fail() { echo "verified-tree: hashing the working tree failed" >&2; exit 2; }

case "$1" in
  record)
    current=$(tree) || fail
    merge_base=$(git -C "$root" merge-base HEAD origin/main) || { echo "verified-tree: no merge-base with origin/main" >&2; exit 2; }
    printf '%s %s\n' "$current" "$merge_base" > "$record"
    echo "verified-tree: recorded ${current:0:10}" ;;
  check)
    [[ -f "$record" ]] || { echo "verified-tree: no record"; exit 1; }
    read -r recorded _ < "$record"
    current=$(tree) || fail
    if [[ "$current" == "$recorded" ]]; then
      echo "verified-tree: tree ${current:0:10} verified"
    else
      echo "verified-tree: tree ${current:0:10} differs from the verified ${recorded:0:10}"
      exit 1
    fi ;;
  base)
    [[ -f "$record" ]] || { echo "verified-tree: no record" >&2; exit 1; }
    read -r _ recorded_base < "$record"
    echo "$recorded_base" ;;
  *) echo "usage: verified-tree.sh record|check|base" >&2; exit 2 ;;
esac
