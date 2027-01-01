#!/usr/bin/env bash
# Checks that the Percolator section still finds its place in GitHub's live pages (#1708, ADR 0073): a public issue's page
# and a public project's side panel, signed in to nothing, with the shipped helpers/issue-section/github.js
# (tests/live_check.swift has what counts as found, missed and unreachable). Needs a Mac with a screen session and swiftc.
# Prints one line per view: `<view>: found`, `<view>: missed: <what>` or `<view>: unreachable: <why>`.
# Exit 0 all found, 1 a view missed, 2 an error or a view that could not be checked (errors win).
# --issues: also opens one issue naming the views missed, or rewrites the open one (gh, $GH_REPO or the checkout's repo;
#   run daily by .github/workflows/issue-section-check.yml). A view that could not be checked never opens one, and nothing
#   closes it: GitHub shows a new layout to some visitors first. Never creates when open issues can't be listed. Exit 0
#   when every view was checked and a miss was filed, else 2.
# Env (tests): PERCOLATOR_SECTION_LIVE_CHECK (run this instead of building live_check.swift), PERCOLATOR_SECTION_VIEWS
#   (`<view>=<url>` lines instead of the two below), PERCOLATOR_SECTION_TRIES, PERCOLATOR_SECTION_SECONDS.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
title="Percolator section: place not found on GitHub's live pages"
# A panel opens only with an itemId. Both are old and stay: our own issue, and one in GitHub's public roadmap since 2021.
views="${PERCOLATOR_SECTION_VIEWS:-Issue page=https://github.com/hsousa/percolator/issues/1705
Project side panel=https://github.com/orgs/github/projects/4247?pane=issue&itemId=184423&issue=github%7Croadmap%7C246}"

issues=0
case "${1:-}" in
  --issues) issues=1 ;;
  "") ;;
  *) echo "usage: issue-section-check.sh [--issues]" >&2; exit 64 ;;
esac

work="$(mktemp -d "${TMPDIR:-/tmp}/issue-section-check.XXXXXX")"
trap 'rm -rf "$work"' EXIT
check="${PERCOLATOR_SECTION_LIVE_CHECK:-}"
if [ -z "$check" ]; then
  check="$work/live_check"
  swiftc -swift-version 6 -warnings-as-errors "$root/helpers/issue-section/tests/live_check.swift" -o "$check" || exit 2
fi
arguments=()
while IFS= read -r view; do arguments+=("$view"); done <<<"$views"
status=0
out="$("$check" "$root/helpers/issue-section" "${PERCOLATOR_SECTION_TRIES:-3}" "${PERCOLATOR_SECTION_SECONDS:-40}" \
  "${arguments[@]}")" || status=$?
printf '%s\n' "$out"
missed="$(grep ': missed: ' <<<"$out" || true)"
failed=0
# Every view has its line, or the check itself broke.
if ((status != 0)) || [ "$(grep -cE ': (found$|missed: |unreachable: )' <<<"$out")" != "${#arguments[@]}" ]; then
  echo "error: the check did not finish (exit $status)" >&2
  failed=1
fi
if grep -q ': unreachable: ' <<<"$out"; then failed=1; fi

if ((issues == 0)) || [ -z "$missed" ]; then
  ((failed == 0)) || exit 2
  [ -z "$missed" ] || exit 1
  exit 0
fi

body="$(
  printf 'The shipped `helpers/issue-section/github.js` no longer finds where the Percolator section goes. '
  printf 'People see no section there, only the button beside the address (ADR 0073).\n\n## Last check\n\n'
  sed 's/^\(..*\)$/- \1/' <<<"$out"
  printf '\n## Pages\n\n'
  sed -E 's/^([^=]+)=(.*)$/- \1: \2/' <<<"$views"
  printf '\n## Fix\n\n'
  printf '1. Open the page signed out. If the issue itself is not there, give `scripts/issue-section-check.sh` another address.\n'
  printf '2. Otherwise GitHub changed its page: take the saved pages again and fix `github.js`, as `docs/internals/browser-host.md` Saved GitHub pages says.\n'
  printf '3. `scripts/issue-section-check.sh` finds every view again. Close this by hand once it does.\n\n'
  printf 'Opened by `.github/workflows/issue-section-check.yml` (#1708), which rewrites it on every miss.\n'
)"
# Listed, not searched: the search index lags, a rerun right after a create would miss it.
if ! number="$(gh issue list --state open --limit 1000 --json number,title \
  --jq "map(select(.title == \"$title\")) | first | .number // empty")"; then
  echo "error: cannot list open issues: nothing filed" >&2
  exit 2
fi
if [ -n "$number" ]; then
  gh issue edit "$number" --body "$body" >/dev/null || exit 2
  echo "updated #$number: $title"
else
  gh issue create --title "$title" --body "$body" || exit 2
fi
((failed == 0)) || exit 2
