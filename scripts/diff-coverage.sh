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
# Exit: 0 all changed executable lines covered, 1 uncovered lines found, 2 usage error, tests failed, the tests left a
# profile in the worktree (a child without LLVM_PROFILE_FILE), or no valid raw profile (truncated/empty ones are named
# and dropped).
set -euo pipefail
export NO_COLOR=1

base="" run=1 lcov=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --base) base="$2"; shift 2 ;;
    --no-run) run=0; shift ;;
    --lcov) lcov="$2"; run=0; shift 2 ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    -*) echo "diff-coverage: unknown option $1" >&2; exit 2 ;;
    *) break ;;
  esac
done
[[ $# -eq 1 ]] || { echo "usage: diff-coverage.sh [--base <ref>] [--no-run | --lcov <file>] <Package>" >&2; exit 2; }
package="$1"
root=$(git rev-parse --show-toplevel)
# packages/<name>, else tools/<name> (ADR 0011: ProjectFormatCheck), as scripts/test.sh.
rel="packages/$package"
[[ -d "$root/$rel/Sources" ]] || rel="tools/$package"
dir="$root/$rel"
[[ -d "$dir/Sources" ]] || { echo "diff-coverage: no package at packages/$package or tools/$package" >&2; exit 2; }
[[ -n "$base" ]] || base=$(git -C "$root" merge-base HEAD origin/main)

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Instrumented through compiler flags, never `swift test --enable-code-coverage`: SwiftPM then runs its own JSON export
# of the whole binary (dependencies included), which passed 5 GB in 3 s for PercolatorUI (#411). The lcov export here
# streams, capped below. Measured peak RSS 2026-11-10: merge 49 MB (Core) / 22 MB (UI), export ≤ 68 MB both.

# Merge + export, unqueued (#1011): seconds of CPU, < 100 MB (#411, #759). Each capped at PERCOLATOR_COVERAGE_EXPORT_CAP
# seconds (600): a hung merge or export must not hold the verify run.
capped() { # capped <stdout> <stderr> <command...>; sets $rc. In its own process group, so the kill reaches the tool and
  # the cap's sleep goes with its subshell.
  local out=$1 err=$2
  shift 2
  rc=0 job_pid="" cap_pid=""
  # Their own groups miss a terminal's Ctrl-C: pass it on (set before either starts).
  trap 'kill -TERM -- ${job_pid:+"-$job_pid"} ${cap_pid:+"-$cap_pid"} 2> /dev/null; exit 130' INT TERM
  set -m
  "$@" > "$out" 2> "$err" &
  job_pid=$!
  (sleep "${PERCOLATOR_COVERAGE_EXPORT_CAP:-600}"; kill -TERM -- "-$job_pid" 2> /dev/null) &
  cap_pid=$!
  set +m
  # The braces take bash's own "Terminated" job notice.
  { wait "$job_pid"; } 2> /dev/null || rc=$?
  kill -TERM -- "-$cap_pid" 2> /dev/null || true
  wait "$cap_pid" 2> /dev/null || true
  trap - INT TERM
}
capped_failed() { # capped_failed <merging|exporting>
  echo "diff-coverage: $1 the coverage failed (exit $rc; 143 = past the ${PERCOLATOR_COVERAGE_EXPORT_CAP:-600} s cap)" >&2
  exit 2
}

# #1094: an instrumented child SIGKILLed mid-write (by a test, or reap-test-root.sh) leaves an empty or truncated
# profile, and LLVM's default --failure-mode=any voids the whole merge for it. Empty ones are deleted first (LLVM skips
# them unnamed); the merge skips truncated ones, warning `warning: <file>: <reason>`. Every dropped one is named; none
# valid -> exit 2 (LLVM 21 exits 0 for truncated + empty only, writing an empty profile).
merge_profiles() { # merge_profiles <raw dir> -> $profdata
  local file dropped=() total=0
  while IFS= read -r file; do
    total=$((total + 1))
    [[ -s "$file" ]] || { dropped+=("${file#"$root"/}: empty"); rm -f "$file"; }
  done < <(find "$1" -name '*.profraw')
  rc=0
  if [[ ${#dropped[@]} -lt $total ]]; then
    capped /dev/null "$work/merge.err" xcrun llvm-profdata merge -sparse --failure-mode=all -o "$profdata" "$1"
    while IFS= read -r file; do dropped+=("${file#"$root"/}"); done \
      < <(sed -n 's/^warning: \(.*\.profraw: .*\)$/\1/p' "$work/merge.err")
  fi
  if [[ ${#dropped[@]} -gt 0 ]]; then
    echo "diff-coverage: dropped ${#dropped[@]} of $total raw profiles (an instrumented child killed mid-write):" >&2
    printf '  %s\n' "${dropped[@]}" >&2
  fi
  if [[ ${#dropped[@]} -ge $total ]]; then
    rm -f "$profdata"
    echo "diff-coverage: no valid raw profile in ${1#"$root"/}" >&2
    exit 2
  fi
  [[ $rc -eq 0 ]] || { cat "$work/merge.err" >&2; capped_failed merging; }
}

covdir="$dir/.build/diff-coverage"
scratch="$dir/.build/coverage"
profdata="$covdir/coverage.profdata"
raw=""
if [[ $run -eq 1 ]]; then
  log="$dir/.build/diff-coverage-test.log"
  rm -rf "$covdir"
  mkdir -p "$covdir/raw"
  touch "$covdir/started"
  echo "diff-coverage: running $package tests with coverage (log: ${log#"$root"/})" >&2
  rc=0
  LLVM_PROFILE_FILE="$covdir/raw/%p-%m.profraw" "$root/scripts/test.sh" "$package" --scratch-path "$scratch" \
    -Xswiftc -profile-generate -Xswiftc -profile-coverage-mapping > "$log" 2>&1 || rc=$?
  # A child spawned without LLVM_PROFILE_FILE writes default.profraw into its cwd (the package dir, or wherever the test
  # pointed it): its counts are missing from this run, and the file is gitignored, so nothing else shows it (#468). Tests
  # pass fixed child environments through CoverageEnvironment (PercolatorCore Tests/Support). Checked whether or not the
  # tests passed; build products and temp dirs outside the worktree are not searched.
  stray=$(find "$root" \( -name .build -o -name .git -o -name build -o -name DerivedData \) -prune -o \
    -name '*.profraw' -newer "$covdir/started" -print)
  if [[ -n "$stray" ]]; then
    echo "diff-coverage: the tests left profiles in the worktree (a child started without LLVM_PROFILE_FILE):" >&2
    while read -r file; do echo "  ${file#"$root"/}" >&2; done <<< "$stray"
    echo "diff-coverage: \`xcrun llvm-profdata show --all-functions <file>\` names the binary; delete the file(s) once fixed" >&2
  fi
  # Also nonzero for a run that ended mid-suite with exit 0 (#825: test-package.sh needs Swift Testing's summary line).
  if [[ $rc -ne 0 ]]; then
    echo "diff-coverage: $package tests failed; coverage would be partial. See ${log#"$root"/}" >&2
    exit 2
  fi
  [[ -z "$stray" ]] || exit 2
  compgen -G "$covdir/raw/*.profraw" > /dev/null \
    || { echo "diff-coverage: the tests wrote no profile into ${covdir#"$root"/}/raw" >&2; exit 2; }
  raw="$covdir/raw"
fi

if [[ -z "$lcov" ]]; then
  [[ -n "$raw" || -f "$profdata" ]] || { echo "diff-coverage: no ${profdata#"$root"/} (run without --no-run)" >&2; exit 2; }
  bin=$(swift build --package-path "$dir" --scratch-path "$scratch" --show-bin-path)
  objects=()
  for bundle in "$bin"/*.xctest; do
    [[ -d "$bundle" ]] || continue
    for exe in "$bundle"/Contents/MacOS/*; do
      if [[ ${#objects[@]} -eq 0 ]]; then objects+=("$exe"); else objects+=(-object "$exe"); fi
    done
  done
  [[ ${#objects[@]} -gt 0 ]] || { echo "diff-coverage: no test bundle in $bin" >&2; exit 2; }
  lcov="$work/coverage.lcov"
  [[ -z "$raw" ]] || merge_profiles "$raw"
  capped "$lcov" /dev/stderr xcrun llvm-cov export -format=lcov --skip-functions -instr-profile "$profdata" \
    -ignore-filename-regex '(/Tests/|/\.build/)' "${objects[@]}"
  [[ $rc -eq 0 ]] || capped_failed exporting
fi

# Added lines per file, as `<absolute path>:<line>`.
git -C "$root" diff -U0 --no-color --no-ext-diff "$base" -- "$rel/Sources" ':(exclude)*.md' \
  | awk -v root="$root" '
      /^\+\+\+ / { file = ($2 == "/dev/null") ? "" : root "/" substr($2, 3); next }
      /^@@ / && file != "" {
        split($3, plus, ","); start = substr(plus[1], 2); count = (plus[2] == "") ? 1 : plus[2]
        for (i = 0; i < count; i++) print file ":" (start + i)
      }' > "$work/changed"
# Untracked new files: every line counts as added.
git -C "$root" ls-files --others --exclude-standard -- "$rel/Sources" ':(exclude)*.md' \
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
