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
  local ok=0
  [[ $rc -eq 0 && "$(tr '\n' ' ' < "$work/out" | sed 's/ $//')" == "$expected" ]] || ok=1
  check "$description" $ok
  [[ $ok -eq 0 ]] || echo "     | expected: $expected"
}

g=guards
b="build:PercolatorUI build:--ios build:--mac"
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
expect "Protocol + Mac app: --mac absorbs build:--mac, UI and iOS app still built" \
  "PercolatorProtocol PercolatorCore PercolatorClient $g build:PercolatorUI build:--ios --mac" packages/PercolatorProtocol/Sources/P/W.swift apps/mac/A.swift
expect "Protocol + iOS app: --ios absorbs build:--ios" \
  "PercolatorProtocol PercolatorCore PercolatorClient $g build:PercolatorUI build:--mac --ios" \
  packages/PercolatorProtocol/Sources/P/W.swift apps/ios/A.swift
expect "all absorbs the build lanes" "all --mac --ios" packages/PercolatorProtocol/Sources/P/W.swift .swiftlint.yml
expect "Slots -> Slots + Core (the app only embeds the built daemon: no build:--mac)" "PercolatorSlots PercolatorCore $g" packages/PercolatorSlots/Sources/Slots/S.swift
touch "$repo/scripts/tests/test-xcslot-cold.sh"
expect "Slots cold detection -> Slots + Core + its live check" "PercolatorSlots PercolatorCore $g scripts/tests/test-xcslot-cold.sh" \
  packages/PercolatorSlots/Sources/Slots/BuildState.swift packages/PercolatorSlots/Sources/xcslot/ColdStateCommand.swift
expect "other Slots sources -> no live check" "PercolatorSlots PercolatorCore $g" packages/PercolatorSlots/Sources/Slots/Ticket.swift
rm "$repo/scripts/tests/test-xcslot-cold.sh"
touch "$repo/scripts/tests/test-gc.sh"
expect "repo config -> Core + test-gc (it checks this repo's disk.disposable, #807)" \
  "PercolatorCore scripts/tests/test-gc.sh" .percolator.json
expect "gitignore -> Core + test-gc + guards (PackageResolvedGuardTests reads it, #1216)" \
  "PercolatorCore $g scripts/tests/test-gc.sh" .gitignore
rm "$repo/scripts/tests/test-gc.sh"
expect "a package's resolved file -> that package + guards only: dependents and apps resolve with their own (#1216)" \
  "PercolatorProtocol PercolatorSlots PercolatorClient PercolatorUI $g" packages/PercolatorProtocol/Package.resolved \
  packages/PercolatorSlots/Package.resolved packages/PercolatorClient/Package.resolved packages/PercolatorUI/Package.resolved
expect "an app project's resolved file -> ProjectFormatCheck + guards + its app" "ProjectFormatCheck $g --mac" \
  apps/mac/Percolator.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
expect "the workspace's resolved file -> ProjectFormatCheck + guards" "ProjectFormatCheck $g" \
  apps/Percolator.xcworkspace/xcshareddata/swiftpm/Package.resolved
expect "Core -> Core" "PercolatorCore $g" packages/PercolatorCore/Sources/PercolatorCore/C.swift
expect "Core tests -> Core" "PercolatorCore $g" packages/PercolatorCore/Tests/PercolatorCoreTests/CTests.swift
expect "Core / Slots manifests -> the Mac app built too (embed-daemon.sh builds their products)" \
  "PercolatorSlots PercolatorCore $g build:--mac" packages/PercolatorCore/Package.swift packages/PercolatorSlots/Package.swift
expect "Client -> Client + Core (MCP/harness kits, Core tests) + UI + apps" "PercolatorCore PercolatorClient PercolatorUI $g --mac --ios" packages/PercolatorClient/Package.swift
expect "UI -> UI + apps" "PercolatorUI $g --mac --ios" packages/PercolatorUI/Sources/PercolatorUI/V.swift
expect "shared package lint config -> all, apps" "all --mac --ios" packages/swiftlint-tests.yml
expect "root lint config -> all, apps" "all --mac --ios" .swiftlint.yml
expect "apps/mac -> --mac" "$g --mac" apps/mac/Sources/App.swift
expect "apps/mac scripts -> --mac + Core (LaunchEffectsTests reads embed-daemon.sh)" "PercolatorCore $g --mac" apps/mac/Scripts/embed-daemon.sh
expect "libghostty-vt pin -> Core (GhosttyVtSmokeTests reads it)" "PercolatorCore" scripts/ghostty-vt/pin
expect "apps/mac project -> --mac + ProjectFormatCheck" "ProjectFormatCheck $g --mac" apps/mac/Percolator.xcodeproj/project.json
expect "apps/ios -> --ios" "$g --ios" apps/ios/Sources/App.swift
expect "apps/ios project -> --ios + ProjectFormatCheck" "ProjectFormatCheck $g --ios" apps/ios/PercolatorCompanion.xcodeproj/project.json
expect "workspace -> ProjectFormatCheck" "ProjectFormatCheck $g" apps/Percolator.xcworkspace/contents.xcworkspacedata
expect "tools/ProjectFormatCheck -> itself" "ProjectFormatCheck $g" tools/ProjectFormatCheck/Sources/P/main.swift
expect "browser host -> --host" "$g --host" helpers/browser-host/src/host.mm
expect "issue section scripts -> --host + the Mac app that ships them" "$g --host build:--mac" helpers/issue-section/section.js
printf 'swiftc "$here/../../helpers/issue-section/tests/live_check.swift"\n' > "$repo/scripts/tests/test-d.sh"
expect "issue section scripts -> --host + the live check's test (#1708)" "$g --host build:--mac scripts/tests/test-d.sh" helpers/issue-section/github.js
expect "issue section pages -> no Mac build" "$g --host scripts/tests/test-d.sh" helpers/issue-section/tests/pages/issue.html
printf '"$here/../chromium-extension.sh"\n' > "$repo/scripts/tests/test-d.sh"
expect "the browsers' extension -> Client (BrowserRegistrationTests), --host, the Mac app, its script's test (#1709)" \
  "PercolatorClient $g --host build:--mac scripts/tests/test-d.sh" helpers/chromium-extension/manifest.json
expect "the extension's tests -> --host" "$g --host" helpers/chromium-extension/tests/extension_tests.swift
expect "the extension's script -> the Mac app, its test" "build:--mac scripts/tests/test-d.sh" scripts/chromium-extension.sh
printf '"$here/../safari-extension.sh"\n' > "$repo/scripts/tests/test-d.sh"
expect "Safari's extension -> --host, the Mac app, its script's test (#1710)" "$g --host build:--mac scripts/tests/test-d.sh" \
  helpers/safari-extension/background.js
expect "Safari's extension ships the shared scripts" "$g --host build:--mac scripts/tests/test-d.sh" helpers/issue-section/section.js
expect "Safari's extension's tests -> --host" "$g --host" helpers/safari-extension/tests/extension_tests.swift
expect "Safari's script -> the Mac app, its test" "build:--mac scripts/tests/test-d.sh" scripts/safari-extension.sh
expect "browser host -> not the live check's test" "$g --host" helpers/browser-host/src/host.mm
rm "$repo/scripts/tests/test-d.sh"
expect "browser host scripts -> --host (guards read only helpers/)" "--host" scripts/browser-host/test.sh
printf 'fetch="$here/../browser-host/fetch-cef.sh"\n' > "$repo/scripts/tests/test-d.sh"
expect "browser host scripts -> --host + the script tests naming them (#1144)" "--host scripts/tests/test-d.sh" \
  scripts/browser-host/fetch-cef.sh
expect "other browser host scripts -> not those tests" "--host" scripts/browser-host/sign.sh
rm "$repo/scripts/tests/test-d.sh"
expect "a script -> the script tests naming it, no guards" "scripts/tests/test-a.sh" scripts/a.sh
expect "test.sh -> its tests, not those naming browser-host/test.sh" "scripts/tests/test-a.sh" scripts/test.sh
expect "a script dir -> the tests naming it" "scripts/tests/test-b.sh" scripts/release-notes/compile.sh
expect "a script test -> itself" "scripts/tests/test-c.sh" scripts/tests/test-c.sh
expect "a nested script-test helper -> every script test" "scripts/tests/test-a.sh scripts/tests/test-b.sh scripts/tests/test-c.sh" scripts/tests/lib/stub.sh
expect "a deleted script test is not a lane" "" scripts/tests/test-gone.sh
expect "a yml inside a package -> that package only" "PercolatorCore $g" packages/PercolatorCore/Tests/Fixtures/config.yml
expect "scripts docs -> guards only" "$g" scripts/AGENTS.md
expect "area agent docs (excluded from every target) -> guards only (#790)" "$g" \
  packages/PercolatorCore/Sources/PercolatorCore/Agents/AGENTS.md packages/PercolatorClient/AGENTS.md \
  packages/PercolatorUI/CLAUDE.md packages/PercolatorProtocol/AGENTS.md apps/mac/AGENTS.md apps/mac/UITests/CLAUDE.md \
  apps/ios/AGENTS.md helpers/browser-host/AGENTS.md
expect "root agent doc -> guards (AGENTS.md size)" "$g" AGENTS.md docs/internals/xcslot.md
expect "docs, commands -> nothing (no guard reads them, #838)" "" \
  docs/internals/xcslot.md .claude/commands/ptr/issue.md README.md
expect "website -> --website only (build + link check), never a Swift lane (#1179)" "--website" \
  website/src/pages/index.astro website/package.json website/public/og.png
expect "release notes -> --website (the release notes page)" "--website" release-notes/next/1.txt
expect "website agent docs -> guards only" "$g" website/AGENTS.md website/CLAUDE.md
printf 'checker="$here/../../website/scripts/check-links.mjs"\n' > "$repo/scripts/tests/test-w.sh"
expect "website scripts -> --website + the script tests naming them" "--website scripts/tests/test-w.sh" \
  website/scripts/check-links.mjs
expect "other website files -> not those tests" "--website" website/src/site.ts
touch "$repo/scripts/tests/test-docs.sh"
expect "docs pages -> --website + test-docs.sh (their covers patterns, #1413)" "--website scripts/tests/test-docs.sh" \
  website/src/content/docs/docs/index.md
rm "$repo/scripts/tests/test-docs.sh"
printf 'run "$here/../website.sh"\n' > "$repo/scripts/tests/test-w.sh"
expect "scripts/website.sh -> --website + its tests" "--website scripts/tests/test-w.sh" scripts/website.sh
rm "$repo/scripts/tests/test-w.sh"
expect "website + Mac app -> each lane, --website after the apps" "$g --mac --website" website/src/site.ts apps/mac/A.swift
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

# --everything (queue-verify.sh checking main alone): every lane with a command of its own, every script test.
(cd "$repo" && "$script" --everything) > "$work/out" 2>&1
[[ $? -eq 0 && "$(tr '\n' ' ' < "$work/out")" == "PercolatorProtocol PercolatorSlots PercolatorCore PercolatorClient PercolatorUI ProjectFormatCheck --host --mac --ios --website "*"scripts/tests/test-a.sh scripts/tests/test-b.sh scripts/tests/test-c.sh"* ]]
check "--everything prints every lane and script test" $?
[[ "$("$script" --packages | tr '\n' ' ')" == "$(head -6 "$work/out" | tr '\n' ' ')" ]]
check "--packages prints the package lanes" $?

# --rebase A..B (#838): after /ptr:done's rebase, only what main's new commits (A..B) and the branch (merge-base with
# origin/main..working tree) both reach. Each case: a fresh repo, main's paths committed and made origin/main, the branch's
# committed on top (the rebased state).
cases=0
rebase_expect() { # rebase_expect <description> <expected lanes> <main's paths, space-separated> <branch's paths...>
  local description=$1 expected=$2 main_paths=$3 r p from
  shift 3
  cases=$((cases + 1)) r="$work/rebase-$cases"
  mkdir -p "$r/scripts/tests"
  git -C "$r" init -q; git -C "$r" config user.name t; git -C "$r" config user.email t@t
  printf 'script="$here/../a.sh"\n' > "$r/scripts/tests/test-a.sh"
  touch "$r/README.md"; git -C "$r" add -A; git -C "$r" commit -qm base
  from=$(git -C "$r" rev-parse HEAD)
  for p in $main_paths; do mkdir -p "$r/$(dirname "$p")"; echo main >> "$r/$p"; done
  git -C "$r" add -A; git -C "$r" commit -qm main
  git -C "$r" update-ref refs/remotes/origin/main HEAD
  for p in "$@"; do mkdir -p "$r/$(dirname "$p")"; echo branch >> "$r/$p"; done
  git -C "$r" add -A; git -C "$r" commit -qm branch
  (cd "$r" && "$script" --rebase "$from..origin/main") > "$work/out" 2>&1
  rc=$? ok=0
  [[ $rc -eq 0 && "$(tr '\n' ' ' < "$work/out" | sed 's/ $//')" == "$expected" ]] || ok=1
  check "--rebase: $description" $ok
  [[ $ok -eq 0 ]] || echo "     | expected: $expected"
}
P=packages/PercolatorProtocol/Sources/P/W.swift C=packages/PercolatorCore/Sources/C/C.swift
rebase_expect "main docs/release notes only -> nothing" "" "docs/internals/x.md release-notes/next/1.txt" "$C"
rebase_expect "both in one package -> its full lane" "PercolatorCore $g" "$C" packages/PercolatorCore/Tests/T/T.swift
rebase_expect "a shared dependent, not the same package -> compile only" "build:PercolatorCore $g" \
  "$C" packages/PercolatorSlots/Sources/Slots/S.swift
rebase_expect "main's wire change vs branch's Mac app -> the Mac app built" "$g build:--mac" "$P" apps/mac/Sources/A.swift
rebase_expect "both in the Mac app -> --mac (it builds the app)" "$g --mac" apps/mac/Sources/A.swift apps/mac/Sources/B.swift
rebase_expect "main's Client vs branch's UI -> UI and both apps compiled" \
  "build:PercolatorUI $g build:--mac build:--ios" packages/PercolatorClient/Sources/C/C.swift packages/PercolatorUI/Sources/U/V.swift
rebase_expect "main's UI vs branch's iOS app -> the iOS app built" "$g build:--ios" packages/PercolatorUI/Sources/U/V.swift apps/ios/Sources/A.swift
rebase_expect "both in one script -> its tests, no guards" "scripts/tests/test-a.sh" scripts/a.sh scripts/a.sh
rebase_expect "agent docs on both sides -> guards only (the doc budget)" "$g" AGENTS.md packages/PercolatorCore/AGENTS.md
rebase_expect "main's agent doc vs branch's script -> nothing" "" AGENTS.md scripts/a.sh
rebase_expect "all on main's side -> the branch's own lanes, compile level" "build:PercolatorCore $g" .swiftlint.yml "$C"
# Lanes reached from outside their package dir: both sides touching those files is "the same code" too.
rebase_expect "both in an app project -> the format check runs" "ProjectFormatCheck $g --mac" \
  apps/mac/Percolator.xcodeproj/project.xcproj apps/mac/Percolator.xcodeproj/project.xcproj
rebase_expect "main's Core tests vs branch's repo disk rules -> Core runs (RepoDisposableRulesTests reads them)" \
  "PercolatorCore" packages/PercolatorCore/Tests/T/RepoDisposableRulesTests.swift .percolator.json
rebase_expect "both in embed-daemon.sh -> Core (LaunchEffectsTests) and --mac run" "PercolatorCore $g --mac" \
  apps/mac/Scripts/embed-daemon.sh apps/mac/Scripts/embed-daemon.sh
rebase_expect "main's Core tests vs branch's libghostty-vt pin -> Core runs (GhosttyVtSmokeTests reads it)" \
  "PercolatorCore" packages/PercolatorCore/Tests/T/GhosttyVtSmokeTests.swift scripts/ghostty-vt/pin
rebase_expect "no lane in common -> nothing" "" "$C" scripts/a.sh
rebase_expect "both in the website -> --website" "--website" website/src/site.ts release-notes/next/1.txt
rebase_expect "main's website vs branch's Core -> nothing" "" website/src/site.ts "$C"
rebase_expect "only guard-read files in common -> guards" "$g" "$C" apps/ios/Sources/A.swift
(cd "$repo" && "$script" --rebase "$base") > "$work/out" 2>&1
check "--rebase without .. exits 2" $([[ $? -eq 2 ]]; echo $?)
(cd "$repo" && "$script" --rebase "nope..$mid") > "$work/out" 2>&1
check "--rebase with a bad ref exits 2" $([[ $? -eq 2 ]]; echo $?)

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

# The guards lane's filter: printed by the script, run by test.sh --guards.
filter=$("$script" --guards-filter)
for suite in AgentsDocSizeGuardTests LayeringGuardTests SuiteTimeLimitGuardTests CancellableWaitGuardTests WallClockWaitGuardTests IndexAfterExpectGuardTests \
  SpawnInheritanceGuardTests BlockingIOGuardTests TestWindowReleaseGuardTests TestWindowGuardTests ManualClockSyncTests BrowserRemoteInputTests LoopbackSourceTests PackageResolvedGuardTests \
  EmptyStateFillGuardTests PaletteCheckmarkGuardTests SafeAreaBarScrollGuardTests StringCatalogGuardTests; do
  [[ "|$filter|" == *"|$suite|"* ]]; check "guards filter runs $suite" $?
done
# The skills run the lane via test.sh --guards (which reads --guards-filter), never a copied filter.
grep -qF -- "scripts/test.sh --guards" "$here/../../.claude/commands/ptr/issue.md"
check "issue.md runs the guards lane via test.sh --guards" $?
for command in issue done; do
  ! grep -qF -- "AgentsDocSizeGuardTests|" "$here/../../.claude/commands/ptr/$command.md"
  check "$command.md holds no copy of the guards filter" $?
done

echo "affected-packages: $failures failures"
[[ $failures -eq 0 ]]
