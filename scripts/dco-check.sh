#!/usr/bin/env bash
# DCO check (#1189; run on every pull request by .github/workflows/dco.yml): every non-merge commit in <base>..<head> of
# the current repo carries a `Signed-off-by:` trailer naming its author (name exact, email case-insensitive).
# Usage: dco-check.sh <base> <head>. Exit 0 all signed off (or nothing to check), 1 some not (listed), 2 bad input.
# Merge commits are skipped (GitHub's "Update branch" makes unsigned ones); the commits they bring in are checked. So are
# GitHub App bots' (author `<id>+<app>[bot]@users.noreply.github.com`): Dependabot signs off as support@github.com. An
# author can claim that address, but the DCO is an attestation, not access control: review still sees the author.
set -uo pipefail

if [[ $# -ne 2 ]]; then
  echo "usage: dco-check.sh <base> <head>" >&2
  exit 2
fi
for rev in "$1" "$2"; do
  git rev-parse --verify -q "$rev^{commit}" > /dev/null || { echo "dco-check: unknown commit $rev" >&2; exit 2; }
done
commits=$(git rev-list --no-merges "$1..$2") || exit 2

lower() { tr '[:upper:]' '[:lower:]' <<< "$1"; }
total=0 bots=0 missing=()
for sha in $commits; do
  name=$(git log -1 --format=%an "$sha") email=$(lower "$(git log -1 --format=%ae "$sha")")
  if [[ "$email" == *"[bot]@users.noreply.github.com" ]]; then bots=$((bots + 1)); continue; fi
  total=$((total + 1))
  ok=0
  while IFS= read -r value; do
    [[ "$value" == *" <"*">" ]] || continue
    signer_name=${value% <*} signer_email=${value##* <}
    signer_email=$(lower "${signer_email%>}")
    if [[ "$signer_name" == "$name" && "$signer_email" == "$email" ]]; then ok=1; break; fi
  done < <(git log -1 --format='%(trailers:key=Signed-off-by,valueonly,unfold)' "$sha")
  [[ $ok -eq 1 ]] || missing+=("$(git log -1 --format='%h %s (author: %an <%ae>)' --abbrev=12 "$sha")")
done

[[ $bots -eq 0 ]] || echo "dco-check: $bots bot commit skipped"
if [[ ${#missing[@]} -eq 0 ]]; then
  echo "dco-check: $total commits signed off"
  exit 0
fi
echo "dco-check: ${#missing[@]} of $total commits lack a Signed-off-by trailer matching their author:"
printf '  %s\n' "${missing[@]}"
echo "Sign off with \`git commit -s\` (existing commits: \`git rebase --signoff <base>\`, then force-push). See CONTRIBUTING.md."
exit 1
