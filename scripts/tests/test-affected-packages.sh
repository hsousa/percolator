#!/usr/bin/env bash
# Tests for scripts/affected-packages.sh (changed paths -> verify lanes) in a throwaway git repo, one check per mapping row.
# Run: scripts/tests/test-affected-packages.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
script="$here/../affected-packages.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
failures=0

check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out"; fi
}

repo="$work/repo"
mkdir -p "$repo/scripts/tests"
git -C "$repo" init -q
git -C "$repo" config user.name t; git -C "$repo" config user.email t@t
# Script tests: test-a covers scripts/a.sh and scripts/test.sh, test-b covers scripts/b.sh and the release-notes dir.
printf 'script="$here/../a.sh"\n"$here/../test.sh"\n' > "$repo/scripts/tests/test-a.sh"
printf 'script="$here/../b.sh"\n"$here/../release-notes/compile.sh"\n' > "$repo/scripts/tests/test-b.sh"
printf 'echo browser-host/test.sh\n' > "$repo/scripts/tests/test-c.sh"
touch "$repo/README.md"
git -C "$repo" add -A; git -C "$repo" commit -qm base
base=$(git -C "$repo" rev-parse HEAD)

# lanes <files...>: the lanes for exactly these paths (`-- <paths>`), one per line, into $work/out.
lanes() { (cd "$repo" && "$script" -- "$@") > "$work/out" 2>&1; rc=$?; }
expect() { # expect <description> <expected lanes, space-separated> <paths...>
  local description=$1 expected=$2
  shift 2
  lanes "$@"
  [[ $rc -eq 0 && "$(tr '\n' ' ' < "$work/out" | sed 's/ $//')" == "$expected" ]]
  check "$description" $?
  [[ $? -eq 0 ]] || echo "     | expected: $expected"
}

g=guards
b="build:PercolatorUI build:--ios"
expect "Protocol sources -> Protocol + Core + Client, UI and iOS app built (#753)" \
  "PercolatorProtocol PercolatorCore PercolatorClient $g $b" packages/PercolatorProtocol/Sources/P/W.swift
expect "Protocol tests -> Protocol + Core + Client, UI and iOS app built" \
  "PercolatorProtocol PercolatorCore PercolatorClient $g $b" packages/PercolatorProtocol/Tests/PTests/T.swift
expect "Protocol manifest -> all (every package + host), apps" "all --mac --ios" packages/PercolatorProtocol/Package.swift
expect "other Protocol package files -> all, apps" "all --mac --ios" packages/PercolatorProtocol/.swiftlint.yml
expect "Protocol + Client: full UI and iOS lanes absorb the build lanes" \
  "PercolatorProtocol PercolatorCore PercolatorClient PercolatorUI $g --mac --ios" \
  packages/PercolatorProtocol/Sources/P/W.swift packages/PercolatorClient/Sources/C/C.swift
expect "Protocol + UI: the UI lane absorbs its build lane" \
  "PercolatorProtocol PercolatorCore PercolatorClient PercolatorUI $g --mac --ios" \
  packages/PercolatorProtocol/Sources/P/W.swift packages/PercolatorUI/Sources/U/V.swift
expect "Protocol + Mac app: --mac, UI and iOS app still built" \
  "PercolatorProtocol PercolatorCore PercolatorClient $g $b --mac" packages/PercolatorProtocol/Sources/P/W.swift apps/mac/A.swift
expect "Protocol + iOS app: --ios absorbs build:--ios" \
  "PercolatorProtocol PercolatorCore PercolatorClient $g build:PercolatorUI --ios" \
  packages/PercolatorProtocol/Sources/P/W.swift apps/ios/A.swift
expect "all absorbs the build lanes" "all --mac --ios" packages/PercolatorProtocol/Sources/P/W.swift .swiftlint.yml
expect "Slots -> Slots + Core" "PercolatorSlots PercolatorCore $g" packages/PercolatorSlots/Sources/Slots/S.swift
touch "$repo/scripts/tests/test-xcslot-cold.sh"
expect "Slots cold detection -> Slots + Core + its live check" "PercolatorSlots PercolatorCore $g scripts/tests/test-xcslot-cold.sh" \
  packages/PercolatorSlots/Sources/Slots/BuildState.swift packages/PercolatorSlots/Sources/xcslot/ColdStateCommand.swift
expect "other Slots sources -> no live check" "PercolatorSlots PercolatorCore $g" packages/PercolatorSlots/Sources/Slots/Ticket.swift
rm "$repo/scripts/tests/test-xcslot-cold.sh"
touch "$repo/scripts/tests/test-gc.sh"
expect "repo config, gitignore -> Core + test-gc (both check this repo's disk.disposable, #807)" \
  "PercolatorCore $g scripts/tests/test-gc.sh" .percolator.json .gitignore
rm "$repo/scripts/tests/test-gc.sh"
expect "Core -> Core" "PercolatorCore $g" packages/PercolatorCore/Sources/PercolatorCore/C.swift
expect "Core tests -> Core" "PercolatorCore $g" packages/PercolatorCore/Tests/PercolatorCoreTests/CTests.swift
expect "Client -> Client + Core (MCP/harness kits, Core tests) + UI + apps" "PercolatorCore PercolatorClient PercolatorUI $g --mac --ios" packages/PercolatorClient/Package.swift
expect "UI -> UI + apps" "PercolatorUI $g --mac --ios" packages/PercolatorUI/Sources/PercolatorUI/V.swift
expect "shared package lint config -> all, apps" "all --mac --ios" packages/swiftlint-tests.yml
expect "root lint config -> all, apps" "all --mac --ios" .swiftlint.yml
expect "apps/mac -> --mac" "$g --mac" apps/mac/Sources/App.swift
expect "apps/mac scripts -> --mac + Core (LaunchEffectsTests reads embed-daemon.sh)" "PercolatorCore $g --mac" apps/mac/Scripts/embed-daemon.sh
expect "apps/mac project -> --mac + ProjectFormatCheck" "ProjectFormatCheck $g --mac" apps/mac/Percolator.xcodeproj/project.json
expect "apps/ios -> --ios" "$g --ios" apps/ios/Sources/App.swift
expect "apps/ios project -> --ios + ProjectFormatCheck" "ProjectFormatCheck $g --ios" apps/ios/PercolatorCompanion.xcodeproj/project.json
expect "workspace -> ProjectFormatCheck" "ProjectFormatCheck $g" apps/Percolator.xcworkspace/contents.xcworkspacedata
expect "tools/ProjectFormatCheck -> itself" "ProjectFormatCheck $g" tools/ProjectFormatCheck/Sources/P/main.swift
expect "browser host -> --host" "$g --host" helpers/browser-host/src/host.mm
expect "browser host scripts -> --host" "$g --host" scripts/browser-host/test.sh
expect "a script -> the script tests naming it" "$g scripts/tests/test-a.sh" scripts/a.sh
expect "test.sh -> its tests, not those naming browser-host/test.sh" "$g scripts/tests/test-a.sh" scripts/test.sh
expect "a script dir -> the tests naming it" "$g scripts/tests/test-b.sh" scripts/release-notes/compile.sh
expect "a script test -> itself" "$g scripts/tests/test-c.sh" scripts/tests/test-c.sh
expect "a nested script-test helper -> every script test" "$g scripts/tests/test-a.sh scripts/tests/test-b.sh scripts/tests/test-c.sh" scripts/tests/lib/stub.sh
expect "a deleted script test is not a lane" "$g" scripts/tests/test-gone.sh
expect "a yml inside a package -> that package only" "PercolatorCore $g" packages/PercolatorCore/Tests/Fixtures/config.yml
expect "scripts docs -> guards only" "$g" scripts/AGENTS.md
expect "area agent docs (excluded from every target) -> guards only (#790)" "$g" \
  packages/PercolatorCore/Sources/PercolatorCore/Agents/AGENTS.md packages/PercolatorClient/AGENTS.md \
  packages/PercolatorUI/CLAUDE.md packages/PercolatorProtocol/AGENTS.md apps/mac/AGENTS.md apps/mac/UITests/CLAUDE.md \
  apps/ios/AGENTS.md helpers/browser-host/AGENTS.md
expect "docs only -> guards (AGENTS.md size, layering...)" "$g" AGENTS.md docs/internals/xcslot.md
expect "release notes / commands -> guards" "$g" release-notes/next/1.txt .claude/commands/ptr/issue.md
expect "several areas merge, each lane once, in order" \
  "PercolatorSlots PercolatorCore PercolatorClient PercolatorUI $g --host --mac --ios scripts/tests/test-a.sh scripts/tests/test-b.sh" \
  scripts/b.sh apps/mac/A.swift packages/PercolatorClient/X.swift helpers/browser-host/x.cc packages/PercolatorCore/Y.swift \
  packages/PercolatorSlots/Z.swift scripts/a.sh packages/PercolatorUI/W.swift
expect "all absorbs packages, guards and host" "all --mac --ios scripts/tests/test-a.sh" \
  packages/PercolatorCore/Y.swift helpers/browser-host/x.cc packages/PercolatorProtocol/P.swift scripts/a.sh

lanes
[[ $rc -eq 0 && ! -s "$work/out" ]]; check "no paths -> no lanes" $?

# Default: the branch since its merge-base with origin/main, plus uncommitted and untracked files.
git -C "$repo" update-ref refs/remotes/origin/main "$base"
mkdir -p "$repo/packages/PercolatorCore" "$repo/apps/mac" "$repo/helpers/browser-host"
echo a > "$repo/packages/PercolatorCore/C.swift"
git -C "$repo" add -A; git -C "$repo" commit -qm core
echo b > "$repo/README.md"
echo c > "$repo/apps/mac/New.swift"
(cd "$repo" && "$script") > "$work/out" 2>&1
[[ $? -eq 0 && "$(tr '\n' ' ' < "$work/out")" == "PercolatorCore $g --mac " ]]
check "default: committed + modified + untracked since the merge-base with origin/main" $?

# --base <ref>: since that ref instead.
git -C "$repo" add -A; git -C "$repo" commit -qm mac
mid=$(git -C "$repo" rev-parse HEAD)
echo d > "$repo/helpers/browser-host/h.cc"
git -C "$repo" add -A; git -C "$repo" commit -qm host
(cd "$repo" && "$script" --base "$mid") > "$work/out" 2>&1
[[ $? -eq 0 && "$(tr '\n' ' ' < "$work/out")" == "$g --host " ]]; check "--base: only changes since that ref" $?

# --range A..B: committed changes between two refs only (what origin/main changed since the verified base).
echo e > "$repo/scripts/a.sh"
(cd "$repo" && "$script" --range "$base..$mid") > "$work/out" 2>&1
[[ $? -eq 0 && "$(tr '\n' ' ' < "$work/out")" == "PercolatorCore $g --mac " ]]; check "--range: that range only, no working tree" $?

(cd "$repo" && "$script" --bogus) > "$work/out" 2>&1
check "unknown option exits 2" $([[ $? -eq 2 ]]; echo $?)
(cd "$repo" && "$script" --range "$base") > "$work/out" 2>&1
check "--range without .. exits 2" $([[ $? -eq 2 ]]; echo $?)
# A failing git call must not read as "nothing affected" (verification would fail open).
(cd "$repo" && "$script" --range "nope..$mid") > "$work/out" 2>&1
check "--range with a bad ref exits 2" $([[ $? -eq 2 ]]; echo $?)
(cd "$repo" && "$script" --base nope) > "$work/out" 2>&1
check "--base with a bad ref exits 2" $([[ $? -eq 2 ]]; echo $?)
git -C "$repo" update-ref -d refs/remotes/origin/main
(cd "$repo" && "$script") > "$work/out" 2>&1
check "no origin/main (no merge-base) exits 2" $([[ $? -eq 2 ]]; echo $?)

# The guards lane's filter: printed by the script, the one issue.md and done.md run (kept identical).
filter=$("$script" --guards-filter)
for suite in AgentsDocSizeGuardTests LayeringGuardTests SuiteTimeLimitGuardTests CancellableWaitGuardTests WallClockWaitGuardTests IndexAfterExpectGuardTests \
  SpawnInheritanceGuardTests BlockingIOGuardTests ManualClockSyncTests BrowserRemoteInputTests LoopbackSourceTests; do
  [[ "|$filter|" == *"|$suite|"* ]]; check "guards filter runs $suite" $?
done
for command in issue done; do
  grep -qF -- "--filter '$filter'" "$here/../../.claude/commands/ptr/$command.md"
  check "$command.md runs the guards lane with the script's filter" $?
done

echo "affected-packages: $failures failures"
[[ $failures -eq 0 ]]
