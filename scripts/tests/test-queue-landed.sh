#!/usr/bin/env bash
# Tests for scripts/queue-landed.sh (closes the issues a landing names, #1594) in a throwaway git repo, with a fake `gh`
# that keeps issues as JSON files.
# Run: scripts/tests/test-queue-landed.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
script="$here/../queue-landed.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null ISSUES="$work/issues" CALLS="$work/calls"
unset PERCOLATOR_QUEUE_BASE PERCOLATOR_QUEUE_HEAD PERCOLATOR_QUEUE_VERIFIED_BASE
mkdir -p "$ISSUES" "$work/bin"
failures=0
check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out" "$CALLS"; fi
}
# gh api graphql … -F number=<n> --jq <path>, gh issue close <n> -R <repo>. A file <n>.stuck: closing it fails.
cat > "$work/bin/gh" << 'FAKE'
#!/usr/bin/env bash
if [[ "$1 $2" == "issue close" ]]; then
  echo "close $3 $5" >> "$CALLS"
  [[ ! -e "$ISSUES/$3.stuck" ]] || exit 1
  jq '.state = "CLOSED"' "$ISSUES/$3" > "$ISSUES/$3.tmp" && mv "$ISSUES/$3.tmp" "$ISSUES/$3"
  exit
fi
for argument in "$@"; do case "$argument" in number=*) number=${argument#number=} ;; esac; done
[[ -f "$ISSUES/$number" ]] || { echo "Could not resolve to an issue" >&2; exit 1; }
# A parent's sub-issues follow the files.
parent=$(jq -r '.parentNumber // empty' "$ISSUES/$number")
if [[ -n "$parent" ]]; then
  children=$(for file in "$ISSUES"/*[0-9]; do jq -c "select(.parentNumber == $parent) | {state}" "$file"; done | jq -sc '{totalCount: length, nodes: .}')
  jq -c --argjson children "$children" --slurpfile parent "$ISSUES/$parent" \
    '.parent = ($parent[0] + {number: .parentNumber, title: "Epic", subIssues: $children})' "$ISSUES/$number"
else
  jq -c . "$ISSUES/$number"
fi
FAKE
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH"

issue() { # issue <n> <state> [open sub-issues] [parent]
  jq -n --arg state "$2" --argjson open "${3:-0}" --argjson parent "${4:-null}" \
    '{__typename: "Issue", state: $state, parentNumber: $parent, parent: null, subIssues: {totalCount: $open, nodes: [range($open) | {state: "OPEN"}]}}' > "$ISSUES/$1"
}
repo="$work/repo"
git init -q -b main "$repo"; git -C "$repo" config user.name t; git -C "$repo" config user.email t@t
commit() { git -C "$repo" commit -q --allow-empty -m "$1"; }
start() { rm -rf "$ISSUES"; mkdir -p "$ISSUES"; : > "$CALLS"; commit "start (#999)"; old=$(git -C "$repo" rev-parse HEAD); }
landed() {
  : > "$CALLS"
  (cd "$repo" && PERCOLATOR_QUEUE_BASE=$old PERCOLATOR_QUEUE_HEAD=$(git rev-parse HEAD) "$script") > "$work/out" 2>&1
  rc=$?
}
closed() { [[ "$(awk '{ print $2 }' "$CALLS" | tr '\n' ' ' | sed 's/ $//')" == "$1" ]]; }
said() { grep -qF -- "$1" "$work/out"; }

start; for n in 1 2 3 4 5; do issue $n OPEN; done
commit "feat: one (#1)"; commit "fix: two and three (#2, #3)"; commit "test: again (#1)"; commit "docs: about #4 and (#5) in passing"; commit 'Revert "feat: five (#5)"'
landed
check "closes the issues that end the landed subjects, once each, nothing else" $([[ $rc -eq 0 ]] && closed "1 2 3" && grep -q "close 1 hsousa/percolator" "$CALLS"; echo $?)
landed
check "a second run closes nothing" $([[ $rc -eq 0 ]] && closed "" && said "#1: already closed"; echo $?)
issue 2 OPEN; landed
check "an issue opened again after the landing stays open" $([[ $rc -eq 0 ]] && closed "" && said "#2: this landing closed it"; echo $?)
old=$(git -C "$repo" rev-parse HEAD); commit "fix: two for real (#2)"; landed
check "the next landing closes it" $([[ $rc -eq 0 ]] && closed "2"; echo $?)

start; issue 10 OPEN; issue 11 OPEN 0 10; issue 12 OPEN 0 10
commit "docs: an ADR (#10)"; jq '.subIssues = {totalCount: 2, nodes: [{state: "OPEN"}, {state: "CLOSED"}]}' "$ISSUES/10" > "$work/t" && mv "$work/t" "$ISSUES/10"
landed
check "an issue with open sub-issues stays open" $([[ $rc -eq 0 ]] && closed "" && said "#10: left open"; echo $?)
start; issue 10 OPEN; issue 11 OPEN 0 10; issue 12 OPEN 0 10
commit "feat: first half (#11)"; landed
check "a parent with one left isn't reported" $([[ $rc -eq 0 ]] && closed "11" && ! said "Parent"; echo $?)
commit "feat: second half (#12)"; landed
check "a parent whose sub-issues are all closed is reported once, not closed" $([[ $rc -eq 0 ]] && closed "12" && [[ $(grep -c "Parent #10 Epic" "$work/out") -eq 1 ]]; echo $?)

start; issue 20 OPEN; issue 21 OPEN
commit $'feat: part one (#20)\n\nWhy.\n\nKeep-Open: #20 needs a week of real use'; commit "feat: other (#21)"; landed
check "Keep-Open leaves that issue open" $([[ $rc -eq 0 ]] && closed "21" && said "#20: kept open"; echo $?)
kept() { # <name> <message>: #23 stays open
  start; issue 23 OPEN; issue 24 OPEN; commit "$2"; commit "fix: x (#24)"; landed
  check "Keep-Open $1" $([[ $rc -eq 0 ]] && closed "24"; echo $?)
}
kept "above another paragraph" $'feat: a (#23)\n\nWhy.\n\nKeep-Open: #23 real use\n\nCo-Authored-By: A <a@b.c>'
kept "right under the text, without #" $'feat: a (#23)\n\nWhy.\nkeep-open: 23 needs 5 days'
kept "for several issues" $'feat: a (#23)\n\nKeep-Open: #7, #23 reason'
kept "in a list" $'feat: a (#23)\n\n- Keep-Open: #23 reason'
kept "with the number last" $'feat: a (#23)\n\nKeep-Open: 2 more weeks for #23'
kept "with a bare number after another" $'feat: a (#23)\n\nKeep-Open: #7 & 23 reason'
for value in " the issue" "" " #7,"; do
  start; issue 23 OPEN; commit $'feat: a (#23)\n\nKeep-Open:'"$value"$'\n#23 reason'; landed
  check "Keep-Open:$value: unclear, closes nothing: exit 1" $([[ $rc -eq 1 ]] && closed "" && said "names no issue"; echo $?)
done
start; issue 20 OPEN; issue 21 OPEN; commit $'feat: one (#20)\n\nKeep-Open: #20 x'; commit "feat: other (#21)"
(cd "$repo" && "$script" --list "$old..HEAD") > "$work/out" 2>&1
check "--list prints them and closes nothing" $([[ "$(cat "$work/out")" == 21 ]]; echo $?)
start; issue 22 OPEN; commit "feat: by hand (#22)"
(cd "$repo" && "$script" "$old..HEAD") > "$work/out" 2>&1; rc=$?
check "a range by hand" $([[ $rc -eq 0 ]] && closed "22"; echo $?)

start; issue 30 OPEN; issue 31 OPEN; touch "$ISSUES/30.stuck"; echo '{"__typename":"PullRequest"}' > "$ISSUES/32"
commit "fix: a (#30)"; commit "fix: b (#404)"; commit "fix: c (#32)"; commit "fix: d (#31)"; landed
check "one that can't be closed or read: exit 1, the others are still closed" $([[ $rc -eq 1 ]] && closed "30 31" && said "#404: could not be read"; echo $?)
check "a pull request is left alone" $(said "#32: a pull request"; echo $?)
rm "$ISSUES/30.stuck"; landed
check "running again closes what failed" $(closed "30"; echo $?)

start; commit "chore: release"; landed
check "no issue named: exit 0" $([[ $rc -eq 0 ]] && closed ""; echo $?)
old=""; landed
check "an unknown base: exit 1, nothing closed" $([[ $rc -eq 1 ]] && closed "" && said "by hand"; echo $?)
old=$(git -C "$repo" commit-tree -m other 'HEAD^{tree}'); landed
check "a base that isn't an ancestor: exit 1" $([[ $rc -eq 1 ]]; echo $?)
(cd "$repo" && "$script") > "$work/out" 2>&1; rc=$?
check "no range: exit 2" $([[ $rc -eq 2 ]]; echo $?)

echo "queue-landed: $failures failures"
[[ $failures -eq 0 ]]
