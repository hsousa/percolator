#!/usr/bin/env bash
# GitHub release helpers shared by scripts/release.sh and scripts/dsyms (sourced, not run). Everything goes through
# `gh`; an asset is judged from the release's asset list (state `uploaded`, SHA-256 `digest`), never from an exit status.
# Tests: scripts/tests/test-release.sh, scripts/tests/test-dsyms.sh (stub gh answering --jq with the real jq).
#
# Needs: GH (gh), gh_attempts (5), gh_sleep (the command waiting between attempts; tests stub it).

GH=${GH:-gh}
gh_attempts=${gh_attempts:-5}
gh_sleep=${gh_sleep:-sleep}

# gh_retry <command...>: run it, retrying 5xx, 429 and network failures; anything else (another 4xx, not signed in, a
# missing file) fails at once. Output on stdout; the last failure's message on stderr. Exit 4 = a 404, 1 = a failure.
gh_retry() {
  local try out err status=0
  err=$(mktemp)
  for ((try = 1; ; try++)); do
    status=0
    out=$("$@" 2> "$err") || status=$?
    if ((status == 0)); then rm -f "$err"; printf '%s' "$out"; return 0; fi
    if grep -q 'HTTP 404' "$err"; then rm -f "$err"; return 4; fi
    gh_transient "$err" || break
    ((try < gh_attempts)) || break
    echo "  retrying in $((1 << try)) s: $(tail -1 "$err")" >&2
    "$gh_sleep" $((1 << try))
  done
  cat "$err" >&2
  rm -f "$err"
  return 1
}

# gh_transient <stderr file>: whether the failure is worth retrying (5xx, 429, the network).
gh_transient() {
  grep -q -i -E 'HTTP (5[0-9][0-9]|429)|timeout|timed out|connection (reset|refused|closed)|could not resolve|no such host|unexpected EOF|TLS handshake|broken pipe|network is unreachable' "$1"
}

# gh_sha256 <file>
gh_sha256() { "${SHASUM:-shasum}" -a 256 "$1" | cut -d' ' -f1; }

# gh_releases_tagged <repo> <tag>: "<id> <draft>" per release of the tag, drafts included (the tags endpoint skips
# drafts, so the list is read).
gh_releases_tagged() {
  gh_retry "$GH" api "repos/$1/releases?per_page=100" --paginate \
    --jq ".[] | select(.tag_name == \"$2\") | \"\\(.id) \\(.draft)\""
}

# gh_release_assets <repo> <id>: "<name> <state> <digest>" per asset (digest "sha256:<hex>", "-" when GitHub lists none).
gh_release_assets() {
  gh_retry "$GH" api "repos/$1/releases/$2" --jq '.assets[] | "\(.name) \(.state) \(.digest // "-")"'
}

# gh_release_with_asset <repo> <name>: "<tag> <state> <digest>" of the first release holding an asset of that name.
gh_release_with_asset() {
  local found
  found=$(gh_retry "$GH" api "repos/$1/releases?per_page=100" --paginate \
    --jq ".[] | .tag_name as \$tag | .assets[] | select(.name == \"$2\") | \"\\(\$tag) \\(.state) \\(.digest // \"-\")\"") ||
    return
  head -1 <<< "$found"
}

# gh_missing_assets <repo> <id> <manifest>: the manifest's names ("<sha256> <name>" lines) the release lacks as a
# complete asset with that digest.
gh_missing_assets() {
  local listed sha name state digest
  listed=$(gh_release_assets "$1" "$2") || return 1
  while read -r sha name; do
    [[ -n "$name" ]] || continue
    state= digest=
    read -r _ state digest <<< "$(awk -v n="$name" '$1 == n' <<< "$listed" | head -1)" || true
    [[ "$state" == uploaded && "$digest" == "sha256:$sha" ]] || echo "$name"
  done < "$3"
}

# gh_upload_assets <repo> <tag> <id> <dir> <manifest>: upload every manifest asset (files in <dir>) the release lacks,
# replacing a half upload or one with another digest; then check the whole list. A re-run sends only what's missing.
gh_upload_assets() {
  local repo=$1 tag=$2 id=$3 dir=$4 manifest=$5 missing name left
  missing=$(gh_missing_assets "$repo" "$id" "$manifest") || { echo "error: can't list the assets of $tag" >&2; return 1; }
  if [[ -z "$missing" ]]; then echo "  every asset is already on $tag"; fi
  while IFS= read -r name; do
    [[ -n "$name" ]] || continue
    echo "  uploading $name"
    gh_retry "$GH" release upload "$tag" "$dir/$name" --repo "$repo" --clobber > /dev/null ||
      { echo "error: uploading $name to $tag failed" >&2; return 1; }
  done <<< "$missing"
  left=$(gh_missing_assets "$repo" "$id" "$manifest") || { echo "error: can't list the assets of $tag" >&2; return 1; }
  [[ -z "$left" ]] || { echo "error: $tag lacks a complete asset with the built SHA-256: $(tr '\n' ' ' <<< "$left")" >&2; return 1; }
}
