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

echo "diff-coverage: $failures failures"
[[ $failures -eq 0 ]]
