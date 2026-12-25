#!/usr/bin/env bash
# What follows a landing (`mergeQueue.landed`, ADR 0061, #1594): closes the issues the landed commits name, as /ptr:done
# does by hand after a push of its own.
#
# Usage:
#   scripts/queue-landed.sh                  in the queue: PERCOLATOR_QUEUE_BASE..PERCOLATOR_QUEUE_HEAD
#   scripts/queue-landed.sh <old>..<new>     after a manual push: the pushed range
#   scripts/queue-landed.sh --list <a>..<b>  only prints the issues it would try to close
#
# Issues: the `(#N)` or `(#N, #M)` groups that end a commit's subject (a revert's quoted subject ends in `"`: none). Closed
# with no comment (that sets the status Done). Left open, and said so:
#   - an issue with open sub-issues (a commit may name the parent, as an ADR does)
#   - one a landed commit keeps with a line `Keep-Open: #N[, #M] <reason>` in its body
#   - a pull request
# A parent whose sub-issues are all closed is reported, never closed.
#
# Safe to run again for the same landing: a closed issue is skipped, and one this landing closed that somebody opened again
# stays open (`$(git rev-parse --git-common-dir)/ptr-landed/<head>-<issue>`).
# Exit: 0, 1 some issue couldn't be read or closed (the others were still handled) or the landed range isn't known, 2 usage.
set -uo pipefail
repo=hsousa/percolator

list=0
if [[ "${1:-}" == --list ]]; then list=1; shift; fi
if [[ $# -eq 1 && "$1" == ?*..?* ]]; then
  old=${1%%..*} new=${1#*..}
elif [[ $# -eq 0 && -n "${PERCOLATOR_QUEUE_HEAD:-}" ]]; then
  old=${PERCOLATOR_QUEUE_BASE:-} new=$PERCOLATOR_QUEUE_HEAD
else
  echo "usage: queue-landed.sh [--list] [<old>..<new>]" >&2
  exit 2
fi
if ! old=$(git rev-parse --verify --quiet "$old^{commit}") || ! new=$(git rev-parse --verify --quiet "$new^{commit}") \
  || ! git merge-base --is-ancestor "$old" "$new"; then
  echo "queue-landed: which commits landed isn't known; close their issues by hand" >&2
  exit 1
fi

subjects=$(git log --reverse --format=%s "$old..$new") || exit 1
# Any `Keep-Open:` line of a body, not only what git takes for a trailer: missing one would close an issue meant to stay.
lines=$(git log --format=%b "$old..$new" | grep -iE '^[[:space:]]*[-*]?[[:space:]]*keep-open:')
kept=" "
while IFS= read -r line; do
  [[ -n "$line" ]] || continue
  value=$(sed -E 's/^[^:]*:[[:space:]]*//; s/[[:space:]]+$//' <<< "$line")
  # The numbers it starts with, and every #N on it: rather one kept too many than one closed.
  numbers=$({ grep -oE '^#?[0-9]+((,|&|\+| |and)+#?[0-9]+)*' <<< "$value"; grep -oE '#[0-9]+' <<< "$value"; } | grep -oE '[0-9]+' | tr '\n' ' ')
  [[ -n "$numbers" && "$value" != *, ]] \
    || { echo "queue-landed: \"$line\" names no issue, or goes on in the next line; nothing closed, close them by hand" >&2; exit 1; }
  kept="$kept$numbers"
done <<< "$lines"
issues=$(grep -oE '(\(#[0-9]+(, ?#[0-9]+)*\) *)+$' <<< "$subjects" | grep -oE '[0-9]+' | awk '!seen[$0]++')
if [[ $list -eq 1 ]]; then
  for issue in $issues; do [[ "$kept" == *" $issue "* ]] || echo "$issue"; done
  exit 0
fi
[[ -n "$issues" ]] || { echo "queue-landed: the landed commits name no issue"; exit 0; }
marks=$(git rev-parse --path-format=absolute --git-common-dir)/ptr-landed
mkdir -p "$marks" || exit 1
find "$marks" -type f -mtime +30 -delete 2> /dev/null

query='query($owner: String!, $name: String!, $number: Int!) { repository(owner: $owner, name: $name) {
  issueOrPullRequest(number: $number) { __typename ... on Issue { state subIssues(first: 100) { totalCount nodes { state } }
    parent { number state title subIssues(first: 100) { totalCount nodes { state } } } } } } }'
read_issue() { gh api graphql -f query="$query" -f owner="${repo%/*}" -f name="${repo#*/}" -F number="$1" --jq .data.repository.issueOrPullRequest; }

failed=0 parents=" "
for issue in $issues; do
  if [[ "$kept" == *" $issue "* ]]; then echo "#$issue: kept open (Keep-Open)"; continue; fi
  if ! json=$(read_issue "$issue") || ! kind=$(jq -er .__typename <<< "$json"); then
    echo "#$issue: could not be read" >&2; failed=1; continue
  fi
  [[ "$kind" == Issue ]] || { echo "#$issue: a pull request, left alone"; continue; }
  if [[ "$(jq -r .state <<< "$json")" == CLOSED ]]; then
    echo "#$issue: already closed"
  elif [[ -e "$marks/$new-$issue" ]]; then
    echo "#$issue: this landing closed it and it was opened again, left open"; continue
  elif ! jq -e '[.subIssues.nodes[] | select(.state == "CLOSED")] | length as $closed | $closed == '"$(jq .subIssues.totalCount <<< "$json")" <<< "$json" > /dev/null; then
    echo "#$issue: left open, it has open sub-issues"; continue
  elif gh issue close "$issue" -R "$repo" > /dev/null; then
    echo "#$issue: closed"
    json=$(read_issue "$issue") || { echo "#$issue: its parent could not be read" >&2; failed=1; continue; }
  else
    echo "#$issue: could not be closed" >&2; failed=1; continue
  fi
  touch "$marks/$new-$issue"
  parent=$(jq -r '.parent | select(. != null and .state == "OPEN") | select(.subIssues | .totalCount == ([.nodes[] | select(.state == "CLOSED")] | length)) | "\(.number) \(.title)"' <<< "$json")
  [[ -z "$parent" || "$parents" == *" ${parent%% *} "* ]] || { parents="$parents${parent%% *} "; echo "Parent #$parent: every sub-issue is closed; close it if it's done"; }
done
exit $failed
