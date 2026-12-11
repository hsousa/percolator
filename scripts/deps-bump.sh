#!/usr/bin/env bash
# deps-bump.sh <identity> <version>: bumps one SwiftPM dependency everywhere (#715; procedure: docs/internals/ci.md
# Dependencies, #1216). <identity> = SwiftPM's: the URL's last component without `.git`, any case (`deps-check.sh`
# issues print the exact command). Rewrites, in tracked files only:
#   - every `.package(url: <it>, exact: "…")` in a Package.swift to `exact: "<version>"`;
#   - its requirement in every app project.xcproj to <version> (the minimum moves, so a resolved older version can't stay);
# then resolves everything that resolves it, packages first: `swift package resolve` per package/tool, then
# `xcodebuild -resolvePackageDependencies` per app project (scheme = project name) and workspace (scheme = its name).
# Commit every file it lists afterwards. Exit 0 done, 2 unknown dependency (nothing touched), 64 usage, else the failing
# resolve's status. CEF is not SwiftPM: `browser-host/fetch-cef.sh --bump`. $PERCOLATOR_DEPS_ROOT overrides the checkout.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${PERCOLATOR_DEPS_ROOT:-$(cd "$here/.." && pwd)}"

if [ $# -ne 2 ] || [[ ! "$2" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-.+)?$ ]]; then
  echo "usage: deps-bump.sh <identity> <X.Y.Z[-suffix]>" >&2
  exit 64
fi
id="$(tr '[:upper:]' '[:lower:]' <<<"$1")"
scratch="$(mktemp -d)"  # never beside a tracked manifest (an interrupted run would leave it in the package/bundle)
trap 'rm -rf "$scratch"' EXIT
version="$2"

# awk: `ident(url)` = SwiftPM identity.
ident='function ident(u, n) { n = u; sub(/\/$/, "", n); sub(/.*\//, "", n); sub(/\.git$/, "", n); return tolower(n) }'
swift_pins="$ident"'
  match($0, /\.package\(url: "[^"]+", exact: "[^"]+"\)/) {
    seg = substr($0, RSTART, RLENGTH); u = seg; sub(/^\.package\(url: "/, "", u); sub(/".*/, "", u)
    if (ident(u) == id) {
      sub(/exact: "[^"]+"/, "exact: \"" v "\"", seg)
      $0 = substr($0, 1, RSTART - 1) seg substr($0, RSTART + RLENGTH); hit = 1
    }
  }
  { print }
  END { exit hit ? 0 : 3 }'
project_pins="$ident"'
  /"repository": "/ { u = $0; sub(/.*"repository": "/, "", u); sub(/".*/, "", u); ours = (ident(u) == id) }
  ours && /"(exact-version|up-to-next-major-version|up-to-next-minor-version)": "/ {
    sub(/": "[^"]+"/, "\": \"" v "\""); ours = 0; hit = 1
  }
  { print }
  END { exit hit ? 0 : 3 }'

# Rewrites <file> with <program>; prints it when it mentions the dependency (changed or already there).
rewrite() { # program file
  local new rc=0
  new="$(mktemp "$scratch/rewrite.XXXXXX")"
  awk -v id="$id" -v v="$version" "$1" "$root/$2" >"$new" || rc=$?
  if [ $rc -ne 0 ]; then
    rm -f "$new"
    [ $rc -eq 3 ] && return 0
    echo "error: cannot rewrite $2" >&2
    exit 1
  fi
  if cmp -s "$new" "$root/$2"; then rm -f "$new"; else cat "$new" >"$root/$2" && rm -f "$new"; fi
  echo "$2"
}

pinned=""
while IFS= read -r -d '' f; do
  pinned="$pinned$(rewrite "$swift_pins" "$f")"$'\n'
done < <(git -C "$root" ls-files -z -- '*Package.swift')
while IFS= read -r -d '' f; do
  pinned="$pinned$(rewrite "$project_pins" "$f")"$'\n'
done < <(git -C "$root" ls-files -z -- '*.xcodeproj/project.xcproj')
if [ -z "${pinned//$'\n'/}" ]; then
  echo "error: no Package.swift or app project pins '$1'" >&2
  exit 2
fi

resolves() { jq -e --arg id "$id" 'any(.pins[]?; (.identity | ascii_downcase) == $id)' "$root/$1" >/dev/null 2>&1; }
mentions() { grep -qxF -- "$1" <<<"$pinned"; }
packages=() projects=() workspaces=()
while IFS= read -r -d '' f; do
  dir="$(dirname "$f")"
  case "$f" in
    *.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved)
      project="${f%/project.xcworkspace/*}"
      if resolves "$f" || mentions "$project/project.xcproj"; then projects+=("$project"); fi ;;
    *.xcworkspace/xcshareddata/swiftpm/Package.resolved)
      resolves "$f" && workspaces+=("${f%/xcshareddata/*}") ;;
    *)
      if [ -f "$root/$dir/Package.swift" ] && { resolves "$f" || mentions "$dir/Package.swift"; }; then
        packages+=("$dir")
      fi ;;
  esac
done < <(git -C "$root" ls-files -z -- '*Package.resolved')

run() { echo "+ $*" >&2; "$@"; }
for p in ${packages[@]+"${packages[@]}"}; do
  run swift package resolve --package-path "$root/$p"
done
for p in ${projects[@]+"${projects[@]}"}; do
  scheme="$(basename "$p" .xcodeproj)"
  run xcodebuild -resolvePackageDependencies -project "$root/$p" -scheme "$scheme"
done
for w in ${workspaces[@]+"${workspaces[@]}"}; do
  scheme="$(basename "$w" .xcworkspace)"
  run xcodebuild -resolvePackageDependencies -workspace "$root/$w" -scheme "$scheme"
done
echo "bumped $1 to $version; commit:" >&2
git -C "$root" status --short -- '*Package.swift' '*Package.resolved' '*.xcproj'
