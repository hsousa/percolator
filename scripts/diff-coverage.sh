#!/usr/bin/env bash
# Changed source lines no test executes: runs a package's tests with coverage, intersects the lcov export with the
# lines added since <base> (committed + working tree). Swift packages only (not apps/mac).
#
# Usage:
#   scripts/diff-coverage.sh PercolatorCore              base = merge-base with origin/main
#   scripts/diff-coverage.sh --base <ref> PercolatorCore
#   scripts/diff-coverage.sh --no-run PercolatorCore     reuse the last coverage run's profile
#   scripts/diff-coverage.sh --lcov <file> PercolatorCore   use this lcov export instead (scripts/tests)
#
# Output: `path:line: source` per uncovered changed executable line, then a summary line. Non-executable lines
# (declarations, braces, comments) carry no coverage data and are skipped. Files with changes but no coverage data at
# all (code outside the test binaries, e.g. executable targets' main) are listed once each.
# Exit: 0 all changed executable lines covered, 1 uncovered lines found, 2 usage error or tests failed.
set -euo pipefail
export NO_COLOR=1

base="" run=1 lcov=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --base) base="$2"; shift 2 ;;
    --no-run) run=0; shift ;;
    --lcov) lcov="$2"; run=0; shift 2 ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    -*) echo "diff-coverage: unknown option $1" >&2; exit 2 ;;
    *) break ;;
  esac
done
[[ $# -eq 1 ]] || { echo "usage: diff-coverage.sh [--base <ref>] [--no-run | --lcov <file>] <Package>" >&2; exit 2; }
package="$1"
root=$(git rev-parse --show-toplevel)
dir="$root/packages/$package"
[[ -d "$dir/Sources" ]] || { echo "diff-coverage: no package at packages/$package" >&2; exit 2; }
[[ -n "$base" ]] || base=$(git -C "$root" merge-base HEAD origin/main)

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

if [[ $run -eq 1 ]]; then
  log="$dir/.build/diff-coverage-test.log"
  mkdir -p "$dir/.build"
  echo "diff-coverage: running $package tests with coverage (log: ${log#"$root"/})" >&2
  if ! "$root/scripts/test.sh" "$package" --enable-code-coverage > "$log" 2>&1; then
    echo "diff-coverage: $package tests failed; coverage would be partial. See ${log#"$root"/}" >&2
    exit 2
  fi
fi

if [[ -z "$lcov" ]]; then
  bin=$(swift build --package-path "$dir" --show-bin-path)
  profdata="$bin/codecov/default.profdata"
  [[ -f "$profdata" ]] || { echo "diff-coverage: no $profdata (run without --no-run)" >&2; exit 2; }
  objects=()
  for bundle in "$bin"/*.xctest; do
    [[ -d "$bundle" ]] || continue
    for exe in "$bundle"/Contents/MacOS/*; do
      if [[ ${#objects[@]} -eq 0 ]]; then objects+=("$exe"); else objects+=(-object "$exe"); fi
    done
  done
  [[ ${#objects[@]} -gt 0 ]] || { echo "diff-coverage: no test bundle in $bin" >&2; exit 2; }
  lcov="$work/coverage.lcov"
  xcrun llvm-cov export -format=lcov --skip-functions -instr-profile "$profdata" \
    -ignore-filename-regex '(/Tests/|/\.build/)' "${objects[@]}" > "$lcov"
fi

# Added lines per file, as `<absolute path>:<line>`.
git -C "$root" diff -U0 --no-color --no-ext-diff "$base" -- "packages/$package/Sources" ':(exclude)*.md' \
  | awk -v root="$root" '
      /^\+\+\+ / { file = ($2 == "/dev/null") ? "" : root "/" substr($2, 3); next }
      /^@@ / && file != "" {
        split($3, plus, ","); start = substr(plus[1], 2); count = (plus[2] == "") ? 1 : plus[2]
        for (i = 0; i < count; i++) print file ":" (start + i)
      }' > "$work/changed"
# Untracked new files: every line counts as added.
git -C "$root" ls-files --others --exclude-standard -- "packages/$package/Sources" ':(exclude)*.md' \
  | while read -r path; do awk -v f="$root/$path" '{ print f ":" FNR }' "$root/$path"; done >> "$work/changed"

# Executable lines with their hit counts, as `<absolute path>:<line> <count>`.
awk -F'[:,]' '/^SF:/ { file = substr($0, 4); next } /^DA:/ { print file ":" $2, $3 }' "$lcov" > "$work/hits"

awk -v root="$root/" '
  FNR == NR { hits[$1] = $2; split($1, part, ":"); known[part[1]] = 1; next }
  {
    split($0, part, ":"); file = part[1]
    if (!(file in known)) { if (!(file in nodata)) { nodata[file] = 1; order[++n] = file }; next }
    if (!($0 in hits)) next
    executable++
    if (hits[$0] == 0) { uncovered++; print $0 > "/dev/stderr" }
  }
  END {
    for (i = 1; i <= n; i++) print "nodata " order[i]
    printf "summary %d %d\n", executable, uncovered
  }' "$work/hits" "$work/changed" 2> "$work/uncovered" > "$work/result"

while IFS=: read -r file line; do
  printf '%s:%s: %s\n' "${file#"$root"/}" "$line" "$(sed -n "${line}p" "$file" | sed 's/^[[:space:]]*//')"
done < "$work/uncovered"
while read -r kind a b; do
  case "$kind" in
    nodata) echo "no coverage data (declarations only, or not in a test binary): ${a#"$root"/}" ;;
    summary) executable=$a; uncovered=$b ;;
  esac
done < "$work/result"
echo "diff-coverage: $package: $uncovered of $executable changed executable lines uncovered (base ${base:0:10})"
[[ $uncovered -eq 0 ]]
