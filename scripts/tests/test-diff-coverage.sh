#!/usr/bin/env bash
# Tests for scripts/diff-coverage.sh (diff × lcov intersection) in a throwaway git repo with a hand-written lcov.
# Run: scripts/tests/test-diff-coverage.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
script="$here/../diff-coverage.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
failures=0

check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out"; fi
}

repo="$work/repo"
src="$repo/packages/Pkg/Sources/Pkg"
mkdir -p "$src"
git -C "$repo" init -q
git -C "$repo" config user.name t; git -C "$repo" config user.email t@t
printf 'struct A {\n  func old() -> Int {\n    1\n  }\n}\n' > "$src/A.swift"
git -C "$repo" add -A; git -C "$repo" commit -qm base
base=$(git -C "$repo" rev-parse HEAD)
repo=$(cd "$repo" && pwd -P); src="$repo/packages/Pkg/Sources/Pkg"

# Committed change: lines 3-5 added (3 covered, 4 uncovered, 5 non-executable brace).
printf 'struct A {\n  func old() -> Int {\n    hit()\n    missed()\n  }\n}\n' > "$src/A.swift"
git -C "$repo" commit -qam change
# Working-tree change in a tracked file with no coverage data, plus an untracked file (line 1 uncovered).
printf 'let x = 1\n' > "$src/Main.swift"
git -C "$repo" add "$src/Main.swift"
printf 'func newer() {\n  run()\n}\n' > "$src/New.swift"

cat > "$work/cov.lcov" << EOF
SF:$src/A.swift
DA:2,1
DA:3,4
DA:4,0
end_of_record
SF:$src/New.swift
DA:1,0
DA:2,0
end_of_record
EOF

(cd "$repo" && "$script" --base "$base" --lcov "$work/cov.lcov" Pkg) > "$work/out" 2>&1
rc=$?
check "exit 1 when uncovered lines exist" $([[ $rc -eq 1 ]]; echo $?)
check "reports the uncovered committed line with source" $(grep -qx 'packages/Pkg/Sources/Pkg/A.swift:4: missed()' "$work/out"; echo $?)
check "skips the covered line" $(! grep -q 'A.swift:3' "$work/out"; echo $?)
check "skips non-executable lines" $(! grep -q 'A.swift:5' "$work/out"; echo $?)
check "counts untracked files" $(grep -qx 'packages/Pkg/Sources/Pkg/New.swift:2: run()' "$work/out"; echo $?)
check "lists files without coverage data" $(grep -qx "no coverage data (declarations only, or not in a test binary): packages/Pkg/Sources/Pkg/Main.swift" "$work/out"; echo $?)
check "summary counts executable changed lines" $(grep -q 'Pkg: 3 of 4 changed executable lines uncovered' "$work/out"; echo $?)

printf 'SF:%s/A.swift\nDA:3,1\nDA:4,1\nend_of_record\nSF:%s/New.swift\nDA:1,1\nDA:2,1\nend_of_record\n' "$src" "$src" > "$work/cov.lcov"
(cd "$repo" && "$script" --base "$base" --lcov "$work/cov.lcov" Pkg) > "$work/out" 2>&1
check "exit 0 when every changed executable line is covered" $?

(cd "$repo" && "$script" --lcov "$work/cov.lcov" Missing) > "$work/out" 2>&1
check "exit 2 for an unknown package" $([[ $? -eq 2 ]]; echo $?)

# A tooling package under tools/ (ADR 0011: ProjectFormatCheck), resolved like scripts/test.sh does.
mkdir -p "$repo/tools/Tool/Sources/Tool"
printf 'func tool() {\n  check()\n}\n' > "$repo/tools/Tool/Sources/Tool/T.swift"
printf 'SF:%s/tools/Tool/Sources/Tool/T.swift\nDA:1,1\nDA:2,0\nend_of_record\n' "$repo" > "$work/tool.lcov"
(cd "$repo" && "$script" --base "$base" --lcov "$work/tool.lcov" Tool) > "$work/out" 2>&1
rc=$?
check "a tools/ package: exit 1 for its uncovered line" $([[ $rc -eq 1 ]]; echo $?)
check "a tools/ package: reports its line" $(grep -qx 'tools/Tool/Sources/Tool/T.swift:2: check()' "$work/out"; echo $?)
rm -rf "$repo/tools"

# The coverage run itself (#411), with stubs: the repo's scripts/test.sh, `swift` and `xcrun` on PATH.
# Every stub logs to $work/log. test.sh writes one profraw next to LLVM_PROFILE_FILE (none with STUB_NO_PROFRAW) and
# with STUB_STRAY also default.profraw in the package dir (a child spawned without LLVM_PROFILE_FILE), and
# exits STUB_TEST_RC; xcrun llvm-cov prints $work/cov.lcov.
mkdir -p "$repo/scripts" "$work/bin" "$work/products/PkgTests.xctest/Contents/MacOS"
touch "$work/products/PkgTests.xctest/Contents/MacOS/PkgTests"
cat > "$repo/scripts/test.sh" << 'STUB'
#!/usr/bin/env bash
echo "test.sh $* PROFILE=${LLVM_PROFILE_FILE-unset}" >> "$STUB_LOG"
if [[ -z "${STUB_NO_PROFRAW:-}" ]]; then
  for kind in ${STUB_PROFRAWS:-good}; do
    case "$kind" in
      good|bad) echo "$kind" > "$(dirname "$LLVM_PROFILE_FILE")/$kind-1_0.profraw" ;;
      empty) : > "$(dirname "$LLVM_PROFILE_FILE")/empty-1_0.profraw" ;;
    esac
  done
fi
[[ -z "${STUB_STRAY:-}" ]] || touch "$(dirname "$0")/../packages/Pkg/default.profraw"
[[ -z "${STUB_STRAY_AT:-}" ]] || { mkdir -p "$(dirname "$(dirname "$0")/../$STUB_STRAY_AT")"; touch "$(dirname "$0")/../$STUB_STRAY_AT"; }
exit "${STUB_TEST_RC:-0}"
STUB
cat > "$work/bin/swift" << 'STUB'
#!/usr/bin/env bash
echo "swift $*" >> "$STUB_LOG"
echo "$STUB_BIN"
STUB
cat > "$work/bin/xcrun" << 'STUB'
#!/usr/bin/env bash
echo "xcrun $*" >> "$STUB_LOG"
case "$1" in
  llvm-profdata) # As LLVM 21 does: a corrupt input warns (fails the merge unless --failure-mode=all), an empty one is
    # skipped silently, "no profile can be merged" only when every input is corrupt (corrupt + empty exits 0).
    [[ -z "${STUB_MERGE_RC:-}" ]] || { echo "error: merge broke" >&2; exit "$STUB_MERGE_RC"; }
    mode=any out="" inputs=()
    shift 2
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --failure-mode=*) mode=${1#*=} ;;
        -sparse) ;;
        -o) out=$2; shift ;;
        *) inputs+=("$1") ;;
      esac
      shift
    done
    good=0 bad=0 empty=0
    for file in $(find "${inputs[@]}" -name '*.profraw'); do
      if [[ ! -s "$file" ]]; then empty=$((empty + 1))
      elif [[ $(cat "$file") == bad ]]; then bad=$((bad + 1)); echo "warning: $file: invalid instrumentation profile data (file header is corrupt)" >&2
      else good=$((good + 1)); fi
    done
    [[ $mode == all || $bad -eq 0 ]] || exit 1
    [[ $bad -eq 0 || $good -gt 0 || $empty -gt 0 ]] || { echo "error: no profile can be merged" >&2; exit 1; }
    touch "$out" ;;
  llvm-cov) [[ -z "${STUB_EXPORT_HANGS:-}" ]] || exec sleep 31.7; cat "$STUB_LCOV"; exit "${STUB_EXPORT_RC:-0}" ;;
esac
STUB
chmod +x "$repo/scripts/test.sh" "$work/bin/"*
covrun() { # covrun <env assignments...> -- <diff-coverage args>; sets $rc, log in $work/log
  : > "$work/log"
  local assignments=()
  while [[ "$1" != -- ]]; do assignments+=("$1"); shift; done
  shift
  (cd "$repo" && env -u PERCOLATOR_COVERAGE_EXPORT_CAP PATH="$work/bin:/usr/bin:/bin" STUB_LOG="$work/log" STUB_BIN="$work/products" \
    STUB_LCOV="$work/cov.lcov" ${assignments[@]+"${assignments[@]}"} "$script" --base "$base" "$@" Pkg) > "$work/out" 2>&1
  rc=$?
}
logged() { grep -q -- "$1" "$work/log"; }
covdir="$repo/packages/Pkg/.build/diff-coverage"

covrun --
check "run: exit 0 when the export covers every changed line" $([[ $rc -eq 0 ]]; echo $?)
scratch="$repo/packages/Pkg/.build/coverage"
logged "^test.sh Pkg --scratch-path $scratch -Xswiftc -profile-generate -Xswiftc -profile-coverage-mapping PROFILE=$covdir/raw/%p-%m.profraw\$"
check "run: tests instrument through compiler flags in .build/coverage, profiles into .build/diff-coverage/raw" $?
# #604: the instrumented build never touches the package's normal .build, so the next plain run doesn't rebuild.
logged "^swift build --package-path $repo/packages/Pkg --scratch-path $scratch --show-bin-path\$"
check "run: test bundles come from the coverage scratch path" $?
! logged 'enable-code-coverage'; check "run: never --enable-code-coverage (SwiftPM's unbounded JSON export)" $?
! logged '^xcslot'; check "run: merge + export run unqueued (#1011: seconds of CPU; capped in the script)" $?
logged "^xcrun llvm-profdata merge -sparse --failure-mode=all -o $covdir/coverage.profdata $covdir/raw\$"
check "run: merges the raw profiles, a corrupt one not failing the merge" $?
! grep -q 'dropped' "$work/out"; check "run: all profiles valid drops none" $?

logged "^xcrun llvm-cov export -format=lcov --skip-functions -instr-profile $covdir/coverage.profdata .*$work/products/PkgTests.xctest/Contents/MacOS/PkgTests\$"
check "run: lcov export of the merged profile over the test bundles" $?

covrun -- --no-run
check "--no-run: exit 0 from the last run's profile" $([[ $rc -eq 0 ]]; echo $?)
! logged '^test.sh'; check "--no-run: runs no tests" $?
! logged 'llvm-profdata'; check "--no-run: merges nothing" $?
logged "^swift build --package-path $repo/packages/Pkg --scratch-path $scratch --show-bin-path\$"
check "--no-run: test bundles from the coverage scratch path" $?
logged "^xcrun llvm-cov export -format=lcov --skip-functions -instr-profile $covdir/coverage.profdata "
check "--no-run: the kept profile is still exported" $?

touch "$covdir/raw/stale.profraw"
covrun STUB_TEST_RC=1 --
check "run: failing tests exit 2" $([[ $rc -eq 2 ]]; echo $?)
! logged "llvm-cov export"; check "run: failing tests export nothing" $?
[[ ! -e "$covdir/raw/stale.profraw" ]]; check "run: starts from an empty profile folder" $?

covrun STUB_NO_PROFRAW=1 --
check "run: no profile written exits 2" $([[ $rc -eq 2 ]]; echo $?)
! logged "llvm-cov export"; check "run: no profile written exports nothing" $?

# A child spawned without LLVM_PROFILE_FILE writes default.profraw into its cwd, the package dir (#468).
stray="$repo/packages/Pkg/default.profraw"
covrun STUB_STRAY=1 --
check "run: a profile left in the package dir exits 2" $([[ $rc -eq 2 ]]; echo $?)
grep -q "packages/Pkg/default.profraw" "$work/out" && grep -q 'llvm-profdata show --all-functions' "$work/out"
check "run: names the stray profile and how to find its binary" $?
! logged "llvm-cov export"; check "run: a stray profile exports nothing" $?
touch -t 202001010000 "$stray"
covrun --
check "run: a stray profile older than the run is not this run's" $([[ $rc -eq 0 ]]; echo $?)
rm -f "$stray"
covrun STUB_STRAY=1 STUB_TEST_RC=1 --
grep -q "packages/Pkg/default.profraw" "$work/out" && grep -q 'tests failed' "$work/out"
check "run: a stray profile is named even when the tests fail" $?
rm -f "$stray"
covrun STUB_STRAY_AT=sub/default.profraw --
check "run: a stray profile anywhere in the worktree exits 2" $([[ $rc -eq 2 ]]; echo $?)
grep -q "^  sub/default.profraw" "$work/out"; check "run: names a stray profile outside the package dir" $?
rm -rf "$repo/sub"
covrun STUB_STRAY_AT=packages/Pkg/.build/x.profraw --
check "run: build products are not searched" $([[ $rc -eq 0 ]]; echo $?)

# #1094: an instrumented child SIGKILLed mid-write leaves a truncated or empty profile; the rest still merge.
covrun STUB_PROFRAWS="good bad empty" --
check "run: a truncated and an empty profile beside a valid one exit 0" $([[ $rc -eq 0 ]]; echo $?)
grep -q 'dropped 2 of 3 raw profiles' "$work/out"; check "run: counts the dropped profiles" $?
grep -q "^  packages/Pkg/.build/diff-coverage/raw/bad-1_0.profraw: invalid instrumentation profile data (file header is corrupt)\$" "$work/out"
check "run: names the truncated profile and why" $?
grep -q "^  packages/Pkg/.build/diff-coverage/raw/empty-1_0.profraw: empty\$" "$work/out"; check "run: names the empty profile" $?
logged "llvm-cov export"; check "run: dropped profiles still export the rest" $?
covrun STUB_PROFRAWS="bad empty" --
check "run: only truncated and empty profiles exit 2" $([[ $rc -eq 2 ]]; echo $?)
grep -q 'no valid raw profile' "$work/out" && grep -q 'bad-1_0.profraw' "$work/out"; check "run: all invalid says so and names them" $?
! logged "llvm-cov export"; check "run: all invalid exports nothing" $?
[[ ! -e "$covdir/coverage.profdata" ]]; check "run: all invalid keeps no profile for --no-run" $?
covrun STUB_PROFRAWS="bad" --
check "run: only a truncated profile exits 2" $([[ $rc -eq 2 ]]; echo $?)
grep -q 'no valid raw profile' "$work/out" && grep -q 'bad-1_0.profraw' "$work/out"; check "run: a lone truncated profile is named" $?
covrun STUB_PROFRAWS="empty" --
check "run: only an empty profile exits 2" $([[ $rc -eq 2 ]]; echo $?)
! logged "llvm-profdata"; check "run: only empty profiles merge nothing" $?
grep -q "^  packages/Pkg/.build/diff-coverage/raw/empty-1_0.profraw: empty\$" "$work/out" && grep -q 'no valid raw profile' "$work/out"
check "run: only empty profiles are named" $?
covrun STUB_MERGE_RC=3 --
check "run: a failed merge exits 2" $([[ $rc -eq 2 ]]; echo $?)
grep -q 'error: merge broke' "$work/out" && grep -q 'merging the coverage failed (exit 3;' "$work/out"
check "run: a failed merge shows its error and exit status" $?
! logged "llvm-cov export"; check "run: a failed merge exports nothing" $?

covrun STUB_EXPORT_RC=1 --
check "run: a failed export exits 2" $([[ $rc -eq 2 ]]; echo $?)
grep -q 'exporting the coverage failed (exit 1;' "$work/out"; check "run: a failed export names its exit status" $?

covrun STUB_EXPORT_HANGS=1 PERCOLATOR_COVERAGE_EXPORT_CAP=1 --
check "run: an export past the cap is killed and exits 2" $([[ $rc -eq 2 ]]; echo $?)
grep -q 'exporting the coverage failed (exit 143; 143 = past the 1 s cap)' "$work/out"; check "run: the cap names itself" $?
! pgrep -f "sleep 31.7" > /dev/null; check "run: nothing of the export is left" $?

# Stopped during the export (a terminal's Ctrl-C, a TERM): the export's own process groups go too. TERM here: a background
# job starts with SIGINT ignored, which bash can't trap.
rm -rf "$covdir"
(cd "$repo" && exec env PATH="$work/bin:/usr/bin:/bin" STUB_LOG="$work/log" STUB_BIN="$work/products" STUB_LCOV="$work/cov.lcov" \
  STUB_EXPORT_HANGS=1 "$script" --base "$base" Pkg) > "$work/out" 2>&1 &
stopped=$!
for _ in $(seq 100); do pgrep -f "sleep 31.7" > /dev/null && break; sleep 0.1; done
kill -TERM "$stopped"
wait "$stopped"; rc=$?
check "run: a stopped run exits 130" $([[ $rc -eq 130 ]]; echo $?)
for _ in $(seq 50); do pgrep -f "sleep 31.7" > /dev/null || break; sleep 0.1; done
! pgrep -f "sleep 31.7" > /dev/null; check "run: a stopped run leaves nothing of the export" $?

rm -rf "$covdir"
covrun -- --no-run
check "--no-run without a profile exits 2" $([[ $rc -eq 2 ]]; echo $?)
! logged "llvm-cov export"; check "--no-run without a profile exports nothing" $?

echo "diff-coverage: $failures failures"
[[ $failures -eq 0 ]]
