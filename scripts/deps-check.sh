#!/usr/bin/env bash
# Compares every pinned dependency with its newest release (#715; policy: docs/internals/ci.md Dependencies).
# Inventory, read from tracked files only: each `.package(url:, exact:)` in a Package.swift, each remote package of an
# app's project.xcproj at its version in that project's Package.resolved (Sparkle), CEF (`fetch-cef.sh --check`), and
# libghostty-vt (`scripts/ghostty-vt/pin` against upstream's `vt-X.Y.Z` tags; a binary target's url is no pin).
# Newest = highest X.Y.Z tag of the URL (`git ls-remote`, a leading `v` dropped); a pin with a suffix (X.Y.Z-sfx) only
# matches tags with the same suffix, a plain pin never a prerelease. Major = first number changed, or the second on 0.x.
# Prints one line per dependency: `<Name> <pin> current`, `<Name> <pin> -> <latest>[ major][ security]`,
# `<Name> <pin> -> <latest> held: <issue>` (`held` below: never filed, not "behind"), or `error: <what>: <why>` (also a
# remote pin it can't parse, an app package missing from its Package.resolved, an empty or unlistable inventory).
# Exit 0 all current, 1 something behind, 2 an error (errors win).
# --issues: also files issues (gh, $GH_REPO or the checkout's repo; run weekly by .github/workflows/deps-check.yml):
#   security deps (CEF via browser-host/cef-update-issue.sh; `security` below) one "Update <Name> to <v>" issue each,
#   retitling an open one for an older version (libghostty-vt too, #1404: a bump by hand); the rest one "Dependencies behind"
#   issue whose body is rewritten each
#   run and which closes when nothing is behind and nothing failed. Never creates when open issues can't be listed.
#   Exit 0, or 2 on any error (lookup or gh).
# Env: PERCOLATOR_DEPS_ROOT (checkout to read, tests), PERCOLATOR_CEF_PIN (compare CEF with this, not the pin),
#   PERCOLATOR_GHOSTTY_VT_REMOTE (libghostty-vt's tag repo, tests), and
#   fetch-cef.sh's PERCOLATOR_CEF_INDEX / PERCOLATOR_CEF_VERSION. Needs git, jq (+ curl for CEF, gh for --issues).
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${PERCOLATOR_DEPS_ROOT:-$(cd "$here/.." && pwd)}"
security=" sparkle swiftterm "  # SwiftPM identities; CEF is always security-relevant
# Held back on purpose: "<identity>:<issue>" (reported as `held: <issue>`, never filed). #92: later grammar templates
# gate scanner.c on a relative `fileExists`, false under Xcode (PercolatorUI Package.swift).
held=" tree-sitter-python:#92 tree-sitter-go:#92 tree-sitter-rust:#92 tree-sitter-ruby:#92 tree-sitter-yaml:#92
  tree-sitter-toml:#92 tree-sitter-html:#92 tree-sitter-css:#92 tree-sitter-c:#92 tree-sitter-cpp:#92 tree-sitter-java:#92 "
rolling_title="Dependencies behind"
export GIT_TERMINAL_PROMPT=0

issues=0
case "${1:-}" in
  --issues) issues=1 ;;
  "") ;;
  *) echo "usage: deps-check.sh [--issues]" >&2; exit 64 ;;
esac

# "<url> <version>" per direct dependency, Package.swift pins first (they win the dedupe below); "! <why>" for a pin it
# can't read. Fails when the checkout can't be listed.
inventory() {
  local swift projects f resolved u v
  swift="$(git -C "$root" ls-files -- '*Package.swift')" || return 1
  projects="$(git -C "$root" ls-files -- '*.xcodeproj/project.xcproj')" || return 1
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    sed -n -E 's/.*\.package\(url: "([^"]+)", exact: "([^"]+)"\).*/\1 \2/p' "$root/$f"
    # A remote binary target's url (checksum on the same or the next line) is no package pin: libghostty-vt below.
    if awk '
        pending { if ($0 !~ /checksum:/) bad = 1; pending = 0 }
        /url: *"[a-z]+:\/\// && !/\.package\(url: "[^"]+", exact: "[^"]+"\)/ && !/checksum:/ { pending = 1 }
        END { exit !(bad || pending) }' "$root/$f"; then
      echo "! $f: a remote pin not written as .package(url: \"…\", exact: \"…\") on one line"
    fi
  done <<<"$swift"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    resolved="$(dirname "$f")/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
    while read -r u; do
      v="$(jq -r --arg u "$u" '.pins[]? | select(.location == $u) | .state.version // empty' "$root/$resolved" \
        2>/dev/null || true)"
      if [ -n "$v" ]; then echo "$u $v"; else u="${u%/}"; u="${u##*/}"; echo "! ${u%.git}: not in $resolved"; fi
    done < <(sed -n -E 's/.*"repository": "([^"]+)".*/\1/p' "$root/$f")
  done <<<"$projects"
}

# "<maj> <min> <patch> <tag>" of the newest tag matching <suffix> (may be empty); nothing when none matches. <prefix>:
# only tags starting with it, stripped (default: an optional leading `v`).
newest_tag() { # url suffix [prefix]
  local refs
  refs="$(git ls-remote --tags --refs "$1" </dev/null 2>/dev/null)" || return 1
  sed -n 's|.*refs/tags/||p' <<<"$refs" | awk -v sfx="$2" -v pfx="${3:-}" '{
      v = $0
      if (pfx == "") sub(/^v/, "", v)
      else if (substr(v, 1, length(pfx)) == pfx) v = substr(v, length(pfx) + 1)
      else next
      if (sfx != "") { if (length(v) <= length(sfx) || substr(v, length(v) - length(sfx) + 1) != sfx) next
                       v = substr(v, 1, length(v) - length(sfx)) }
      if (v !~ /^[0-9]+\.[0-9]+\.[0-9]+$/) next
      split(v, p, "."); print p[1], p[2], p[3], $0
    }' | sort -k1,1n -k2,2n -k3,3n | tail -n 1
}

behind=""  # lines "name|identity|url|pin|latest|tag|major|security"
errors=""  # lines "name: why"
add_error() { errors="$errors$1"$'\n'; echo "error: $1"; }

if ! listed="$(inventory)"; then
  add_error "inventory: cannot list the tracked manifests of $root"
elif [ -z "$(grep -v '^!' <<<"$listed")" ]; then
  add_error "inventory: no pinned dependency in $root"
fi
while IFS= read -r line; do
  [ -n "$line" ] && add_error "${line#! }"
done < <(grep '^!' <<<"${listed:-}" || true)

while read -r name id url pin; do
  [ -n "$name" ] || continue
  if [[ ! "$pin" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)(-.+)?$ ]]; then
    add_error "$name: pin '$pin' is not X.Y.Z[-suffix]"
    continue
  fi
  p1=${BASH_REMATCH[1]} p2=${BASH_REMATCH[2]} p3=${BASH_REMATCH[3]} sfx=${BASH_REMATCH[4]}
  if ! newest="$(newest_tag "$url" "$sfx")"; then
    add_error "$name: cannot list the tags of $url"
    continue
  fi
  if [ -z "$newest" ]; then
    add_error "$name: no X.Y.Z$sfx tag in $url"
    continue
  fi
  read -r l1 l2 l3 tag <<<"$newest"
  if ((l1 < p1 || (l1 == p1 && (l2 < p2 || (l2 == p2 && l3 <= p3))))); then
    echo "$name $pin current"
    continue
  fi
  latest="$l1.$l2.$l3$sfx" major=0 sec=0
  ((l1 != p1 || (p1 == 0 && l2 != p2))) && major=1
  [[ "$security" == *" $id "* ]] && sec=1
  if [[ "$held" == *[[:space:]]"$id:"* ]]; then
    why="${held#*[[:space:]]"$id:"}"
    echo "$name $pin -> $latest held: ${why%%[[:space:]]*}"
    continue
  fi
  echo "$name $pin -> $latest$( ((major)) && echo " major")$( ((sec)) && echo " security")"
  behind="$behind$name|$id|$url|$pin|$latest|$tag|$major|$sec"$'\n'
done < <(grep -v '^!' <<<"${listed:-}" | awk 'NF {
    n = $1; sub(/\/$/, "", n); sub(/.*\//, "", n); sub(/\.git$/, "", n); id = tolower(n)
    if (!seen[id]++) print n, id, $1, $2
  }' | sort -f -k1,1)

cef_status=0
cef_out="$("$here/browser-host/fetch-cef.sh" --check ${PERCOLATOR_CEF_PIN:+"$PERCOLATOR_CEF_PIN"})" || cef_status=$?
cef_field() { sed -n "s/^$1: //p" <<<"$cef_out"; }
case $cef_status in
  0) echo "CEF $(cef_field pinned) current" ;;
  1) echo "CEF $(cef_field pinned) -> $(cef_field latest) security" ;;
  *) add_error "CEF: the CEF builds index check failed" ;;
esac

# libghostty-vt: the version in scripts/ghostty-vt/pin against upstream's newest `vt-X.Y.Z` tag. Package.swift's
# binary target points at our own rebuilt zip, so the pin file is the version; the bump is by hand (zig + publish).
ghostty_latest="" ghostty_major=0
ghostty_remote="${PERCOLATOR_GHOSTTY_VT_REMOTE:-https://github.com/ghostty-org/ghostty}"
ghostty_pin="$(sed -n 's/^GHOSTTY_VT_VERSION=//p' "$root/scripts/ghostty-vt/pin" 2>/dev/null || true)"
if [[ ! "$ghostty_pin" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
  add_error "libghostty-vt: no X.Y.Z GHOSTTY_VT_VERSION in scripts/ghostty-vt/pin"
elif ! newest="$(newest_tag "$ghostty_remote" "" vt-)"; then
  add_error "libghostty-vt: cannot list the tags of $ghostty_remote"
elif [ -z "$newest" ]; then
  add_error "libghostty-vt: no vt-X.Y.Z tag in $ghostty_remote"
else
  p1=${BASH_REMATCH[1]} p2=${BASH_REMATCH[2]} p3=${BASH_REMATCH[3]}
  read -r l1 l2 l3 tag <<<"$newest"
  if ((l1 < p1 || (l1 == p1 && (l2 < p2 || (l2 == p2 && l3 <= p3))))); then
    echo "libghostty-vt $ghostty_pin current"
  else
    ghostty_latest="$l1.$l2.$l3"
    ((l1 != p1 || (p1 == 0 && l2 != p2))) && ghostty_major=1
    echo "libghostty-vt $ghostty_pin -> $ghostty_latest$( ((ghostty_major)) && echo " major")"
  fi
fi

if ((issues == 0)); then
  [ -n "$errors" ] && exit 2
  [ -n "$behind" ] || ((cef_status == 1)) || [ -n "$ghostty_latest" ] && exit 1
  exit 0
fi

# --issues. Listed, not searched: the search index lags, a rerun right after a create would miss it.
if ! open="$(gh issue list --state open --limit 1000 --json number,title)"; then
  echo "error: cannot list open issues: nothing filed" >&2
  exit 2
fi
failed=0
number_titled() { jq -r --arg t "$1" 'first(.[] | select(.title == $t) | .number) // empty' <<<"$open"; }
# An open "<prefix><X.Y.Z[-sfx]>" issue (this script's own title shape: a person's "Update X to 3 (plan)" never matches).
number_prefixed() {
  jq -r --arg p "$1" 'first(.[] | select(.title | startswith($p))
    | select(.title[($p | length):] | test("^[0-9]+\\.[0-9]+\\.[0-9]+(-[^ ]+)?$")) | .number) // empty' <<<"$open"
}

if ((cef_status == 1)); then
  "$here/browser-host/cef-update-issue.sh" ${PERCOLATOR_CEF_PIN:+"$PERCOLATOR_CEF_PIN"} || failed=1
fi

security_body() { # name id url pin latest tag major
  local link="${3%.git}/releases/tag/$6"
  printf 'The app pins %s `%s`; `%s` is out: %s. %s is security-relevant: bump within a week.\n\n' "$1" "$4" "$5" "$link" "$1"
  printf '## Bump\n\n'
  [ "$7" = 1 ] && printf 'Major version: read its changelog for breaking changes first.\n\n'
  printf '1. `scripts/deps-bump.sh %s %s`: rewrites every pin and re-resolves every `Package.resolved`.\n' "$2" "$5"
  printf '2. Its re-check notes in `docs/internals/ci.md` Dependencies, then the lanes `scripts/affected-packages.sh` prints.\n'
  printf '3. A `FIXED` release note (`/ptr:release-note`) when the release fixes something people hit.\n\n'
  printf 'Opened by `.github/workflows/deps-check.yml` (#715).\n'
}

rows() { # major(0|1)
  local name id url pin latest tag major sec
  while IFS='|' read -r name id url pin latest tag major sec; do
    [ -n "$name" ] && [ "$sec" = 0 ] && [ "$major" = "$1" ] && printf '| %s | %s | %s | `scripts/deps-bump.sh %s %s` |\n' \
      "$name" "$pin" "$latest" "$id" "$latest"
  done <<<"$behind"
  return 0
}

rolling_body() { # minor-rows major-rows
  printf 'Pinned dependencies with a newer release, rewritten weekly by `.github/workflows/deps-check.yml` (#715). '
  printf 'Bump them in one batch at most monthly: the command per row, then the re-check notes in `docs/internals/ci.md` '
  printf 'Dependencies and the lanes `scripts/affected-packages.sh` prints. Security-relevant ones have their own issues.\n'
  if [ -n "$1" ]; then
    printf '\n## Minor and patch\n\n| Dependency | Pinned | Latest | Bump |\n|---|---|---|---|\n%s\n' "$1"
  fi
  if [ -n "$2" ]; then
    printf '\n## Major\n\nEach gets its own issue when picked up: read the changelog for breaking changes.\n\n'
    printf '| Dependency | Pinned | Latest | Bump |\n|---|---|---|---|\n%s\n' "$2"
  fi
  if [ -n "$errors" ]; then
    printf '\n## Errors\n\nThe last run could not check these:\n\n'
    sed -n 's/^\(..*\)$/- \1/p' <<<"$errors"
  fi
}

while IFS='|' read -r name id url pin latest tag major sec; do
  [ -n "$name" ] && [ "$sec" = 1 ] || continue
  title="Update $name to $latest"
  body="$(security_body "$name" "$id" "$url" "$pin" "$latest" "$tag" "$major")"
  if [ -n "$(number_titled "$title")" ]; then
    echo "already open: $title"
  elif n="$(number_prefixed "Update $name to ")" && [ -n "$n" ]; then
    gh issue edit "$n" --title "$title" --body "$body" </dev/null >/dev/null && echo "retitled #$n: $title" || failed=1
  else
    gh issue create --title "$title" --body "$body" </dev/null || failed=1
  fi
done <<<"$behind"

ghostty_body() {
  printf 'The terminal engine pins libghostty-vt `%s` (`scripts/ghostty-vt/pin`); upstream tagged `vt-%s`: %s/releases/tag/vt-%s.\n\n' \
    "$ghostty_pin" "$ghostty_latest" "${ghostty_remote%.git}" "$ghostty_latest"
  printf '## Bump\n\n'
  ((ghostty_major)) && printf 'Major version: ADR 0049 covers 1.x only, a new major needs a new ADR first.\n\n'
  printf 'By hand on a Mac with zig (`scripts/deps-bump.sh` cannot): the steps in `docs/internals/ghostty-vt.md` '
  printf '"Bumping the pin": edit the pin, `scripts/ghostty-vt/build.sh --publish`, paste the printed `url:` and '
  printf '`checksum:` into the `GhosttyVt` binary target in `packages/PercolatorCore/Package.swift`, update '
  printf '`THIRD_PARTY_NOTICES.md` if needed, then the tests listed there.\n\n'
  printf 'Opened by `.github/workflows/deps-check.yml` (#715).\n'
}
if [ -n "$ghostty_latest" ]; then
  title="Update libghostty-vt to $ghostty_latest"
  if [ -n "$(number_titled "$title")" ]; then
    echo "already open: $title"
  elif n="$(number_prefixed "Update libghostty-vt to ")" && [ -n "$n" ]; then
    gh issue edit "$n" --title "$title" --body "$(ghostty_body)" </dev/null >/dev/null && echo "retitled #$n: $title" ||
      failed=1
  else
    gh issue create --title "$title" --body "$(ghostty_body)" </dev/null || failed=1
  fi
fi

minor_rows="$(rows 0)"
major_rows="$(rows 1)"
n="$(number_titled "$rolling_title")"
if [ -n "$minor_rows$major_rows" ] || { [ -n "$errors" ] && [ -n "$n" ]; }; then
  body="$(rolling_body "$minor_rows" "$major_rows")"
  if [ -n "$n" ]; then
    gh issue edit "$n" --body "$body" >/dev/null && echo "updated #$n: $rolling_title" || failed=1
  else
    gh issue create --title "$rolling_title" --body "$body" || failed=1
  fi
elif [ -n "$n" ] && [ -z "$errors" ]; then
  gh issue close "$n" --comment "Nothing behind: every pinned dependency is on its newest release." || failed=1
fi

[ -n "$errors" ] || ((failed)) && exit 2
exit 0
