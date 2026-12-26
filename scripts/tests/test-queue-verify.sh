#!/usr/bin/env bash
# Tests for scripts/queue-verify.sh (the merge queue's verify command, #1594) in a throwaway git repo with the real
# affected-packages.sh and verified-tree.sh, and fakes for the lanes' commands (test.sh, build.sh, website.sh). The evidence
# cases run this checkout's xcslot shims (#1606) in a throwaway XCSLOT_HOME: only `swift`, `xcodebuild` and `xcrun` are fake
# there, with event streams and result bundles cut from real `swift test` (6.4) and `xcodebuild` (27) output.
# Run: scripts/tests/test-queue-verify.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
xcslot=$("$here/../checkout-xcslot.sh") || { echo "FAIL building xcslot"; exit 1; }
work=$(cd -- "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null PERCOLATOR_VERIFY_POLL=0.05
unset PERCOLATOR_QUEUE_BASE PERCOLATOR_QUEUE_HEAD PERCOLATOR_QUEUE_VERIFIED_BASE PERCOLATOR_QUEUE_CACHE PERCOLATOR_VERIFY_JOBS XCSLOT_RERUN_FAILED XCSLOT_TEST_REPORT
export CONTROL="$work/control" CALLS="$work/calls"
export XCSLOT="$xcslot" TOOLS="$work/tools"
mkdir -p "$CONTROL" "$work/bin" "$TOOLS" "$work/home"
export PATH="$work/bin:$PATH"
failures=0
: > "$CALLS"
check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out" "$CALLS"; fi
}

# MARK: Fakes

# A fake lane command: logs its call, then sources $CONTROL/<name>.<nth call>, else $CONTROL/<name>, else passes.
cat > "$work/fake.sh" << 'FAKE'
name=$1; shift
bundle="" previous=""
for argument in "$@"; do [[ "$previous" != -resultBundlePath ]] || bundle=$argument; previous=$argument; done
echo "$name $*" | sed -E 's# -resultBundlePath [^ ]+##' >> "$CALLS"
[[ -z "${PERCOLATOR_QUEUE_BASE+x}${PERCOLATOR_QUEUE_HEAD+x}${PERCOLATOR_QUEUE_VERIFIED_BASE+x}${PERCOLATOR_QUEUE_CACHE+x}" ]] || echo "leaked the queue's environment" >> "$CALLS"
tool=swift
[[ "${1:-}" != --mac && "${1:-}" != --ios ]] || tool=xcodebuild
# The lanes with a test report; the others must not ask for one.
if [[ "$name" == test.sh && "$1" != --host && "${2:-}" != --build ]]; then
  [[ "${XCSLOT_RERUN_FAILED:-}" == 1 && -n "${XCSLOT_TEST_REPORT:-}" ]] || echo "no rerun or report asked for: $*" >> "$CALLS"
  default() { report; }
else
  [[ -z "${XCSLOT_RERUN_FAILED+x}${XCSLOT_TEST_REPORT+x}" ]] || echo "leaked the shims' switches: $name $*" >> "$CALLS"
  default() { :; }
fi
# report [jq filter]: the line a shim leaves after a proven run, changed by the filter.
report() {
  jq -cn --arg tool "$tool" '{api: 1, kind: "testReport", tool: $tool, label: "x", exit: 0, proven: true, testCount: 1, failedTests: [], flakyTests: []}'" | ${1:-.}" >> "$XCSLOT_TEST_REPORT"
}
# shims: the real shim runs the fake tool (its nth run: $CONTROL/run.<n>), then a package's iOS build ($CONTROL/ios), as test.sh does.
shims() {
  local command=(swift -- test --package-path packages/PercolatorSlots) status=0
  [[ $tool == swift ]] || command=(xcodebuild -- test -scheme Percolator -destination platform=macOS -only-testing:PercolatorMacTests -resultBundlePath "$bundle")
  env -i PATH="$TOOLS:/usr/bin:/bin" HOME="$TOOLS/../home" XCSLOT_HOME="$TOOLS/../home/xcslot" XCSLOT_VM_IMAGES_DIR="$TOOLS/../home/vm-images" \
    XCSLOT_MEMORY_PRESSURE=normal XCSLOT_XCRUN="$TOOLS/fake-xcrun" CONTROL="$CONTROL" CALLS="$CALLS" TOOLS="$TOOLS" \
    XCSLOT_RERUN_FAILED="$XCSLOT_RERUN_FAILED" XCSLOT_TEST_REPORT="$XCSLOT_TEST_REPORT" "$XCSLOT" shim "${command[@]}" || status=$?
  if [[ -f "$CONTROL/ios" ]]; then source "$CONTROL/ios" || { [[ $status -ne 0 ]] || status=1; }; fi
  exit $status
}
key=$(tr '/ :' '___' <<< "$name $1")
nth=$(($(cat "$CONTROL/.count.$key" 2> /dev/null || echo 0) + 1))
echo "$nth" > "$CONTROL/.count.$key"
if [[ -f "$CONTROL/$key.$nth" ]]; then source "$CONTROL/$key.$nth"
elif [[ -f "$CONTROL/$key" ]]; then source "$CONTROL/$key"
else default; fi
exit 0
FAKE

# The fake `swift` and `xcodebuild` behind the real shims.
cat > "$TOOLS/swift" << 'FAKE'
#!/bin/bash
for argument in "$@"; do [[ "$argument" != build-for-testing ]] || exit 0; done
stream="" bundle="" previous=""
for argument in "$@"; do
  case "$previous" in --event-stream-output-path) stream=$argument ;; -resultBundlePath) bundle=$argument ;; esac
  previous=$argument
done
echo "${0##*/} $*" | sed -E 's# (--event-stream-output-path|-resultBundlePath|-j|-jobs) [^ ]+##g' >> "$CALLS"
event() { echo '{"kind":"event","payload":{"kind":"'"$1"'"'"${2:+,\"testID\":\"$2\"}${3:-}"'}}' >> "$stream"; }
issue() { event issueRecorded "$1" ',"issue":{"isFailure":'"$2"',"isKnown":'"$3"'}'; }
started() { event runStarted; }
ended() { event runEnded; }
# ran <id> <name> [bad|known|cancelled]
ran() {
  printf '{"kind":"test","payload":{"id":"%s","kind":"function","name":"%s"}}\n' "$1" "$2" >> "$stream"
  case "${3:-}" in bad) issue "$1" true false ;; known) issue "$1" false true ;; cancelled) event testCancelled "$1" ;; esac
  event testEnded "$1"
}
passed() { echo "✔ Test run with 1 test in 1 suite passed after 0.1 seconds."; }
# failed [target line]: how `swift test` ends.
failed() {
  printf '✘ Test run with 2 tests in 2 suites failed after 0.1 seconds with 1 issue.\nNote: Some test targets reported failures:\n  - SlotsTests (Swift Testing)\n'
  [[ -z "${1:-}" ]] || echo "  - $1"
  exit 1
}
bad='SlotsTests.Outer/Inner/bad(_:)/t.swift:7:4'
good() { started; ran 'SlotsTests.Fine/ok()/f.swift:1:2' 'ok()'; ended; passed; }
flaky_run() { started; ran 'SlotsTests.Fine/ok()/f.swift:1:2' 'ok()' known; ran "$bad" 'bad(_:)' bad; ended; }
retried() { started; ran "$bad" 'bad(_:)'; ended; passed; }
# app <Passed|Failed> [test] [failure text]: a result bundle with one test, or none.
app() {
  local tests='[]' failures='[]'
  [[ -z "${2:-}" ]] || tests='[{"nodeType":"Test Case","nodeIdentifier":"'$2'","result":"'$1'"}]'
  [[ "$1" == Passed ]] || failures='[{"failureText":"'${3:-Expectation failed: 1 == 2}'","targetName":"PercolatorMacTests","testIdentifierString":"'$2'"}]'
  mkdir -p "$bundle"
  printf '{"result":"%s","totalTestCount":%s,"failedTests":%s,"testFailures":%s}' "$1" "$(jq length <<< "$tests")" "$(jq length <<< "$failures")" "$failures" > "$bundle/summary.json"
  printf '{"testNodes":[{"nodeType":"Test Plan","name":"P","result":"%s","children":[{"nodeType":"Unit test bundle","name":"PercolatorMacTests","result":"%s","children":%s}]}]}' "$1" "$1" "$tests" > "$bundle/tests.json"
}
nth=$(($(cat "$CONTROL/.count.run" 2> /dev/null || echo 0) + 1))
echo "$nth" > "$CONTROL/.count.run"
[[ ! -f "$CONTROL/run.$nth" ]] || source "$CONTROL/run.$nth"
exit 0
FAKE
ln "$TOOLS/swift" "$TOOLS/xcodebuild"
# xcresulttool get test-results <summary|tests> --path <bundle> --compact
printf '#!/bin/sh\ncat "$6/$4.json"\n' > "$TOOLS/fake-xcrun"
chmod +x "$TOOLS/"*
printf '#!/bin/sh\necho "Xcode ${FAKE_XCODE:-27.3}"\n' > "$work/bin/xcodebuild"
chmod +x "$work/bin/"*

repo="$work/repo"
mkdir -p "$repo/scripts/tests" "$repo/packages/PercolatorSlots/Sources" "$repo/packages/PercolatorUI/Sources" "$repo/packages/PercolatorCore" "$repo/apps/mac" "$repo/docs" "$repo/release-notes" "$repo/website"
cp "$here/../queue-verify.sh" "$here/../affected-packages.sh" "$here/../verified-tree.sh" "$repo/scripts/"
for name in test.sh build.sh website.sh; do
  printf '#!/usr/bin/env bash\nset -- %s "$@"\nsource "%s/fake.sh"\n' "$name" "$work" > "$repo/scripts/$name"
done
printf '#!/usr/bin/env bash\n# scripts/thing.sh\nset -- test-thing.sh "$@"\nsource "%s/fake.sh"\n' "$work" > "$repo/scripts/tests/test-thing.sh"
chmod +x "$repo/scripts/"*.sh "$repo/scripts/tests/"*.sh
echo 0 | tee "$repo/packages/PercolatorSlots/Sources/a.swift" "$repo/packages/PercolatorUI/Sources/a.swift" "$repo/apps/mac/a.swift" "$repo/docs/a.md" > /dev/null
echo "*.ignored" > "$repo/.gitignore"
g() { git -C "$repo" "$@"; }
g init -q -b main; g config user.name t; g config user.email t@t
g add -A; g commit -qm base
g update-ref refs/remotes/origin/main HEAD
main=$(g rev-parse HEAD)
serial=0
# change <path...>: a commit on top of the current one; every tree is new.
change() { local path; serial=$((serial + 1)); for path in "$@"; do echo "$serial" > "$repo/$path"; done; g add -A; g commit -qm "change $serial"; }
# fresh <path...>: a new branch off main with these files changed, no fakes set, no calls.
fresh() { g checkout -q --detach "$main"; [[ $# -eq 0 ]] || change "$@"; reset; }
reset() { cat "$CALLS" >> "$work/all-calls"; rm -rf "$CONTROL"; mkdir -p "$CONTROL"; : > "$CALLS"; }
fake() { cat > "$CONTROL/$1"; }
session() { (cd "$repo" && scripts/queue-verify.sh "$@") > "$work/out" 2>&1; rc=$?; }
# queue <base> [verified base]: as the merge queue runs it.
queue() {
  (cd "$repo" && PERCOLATOR_QUEUE_BASE=$1 PERCOLATOR_QUEUE_HEAD=$(git rev-parse HEAD) PERCOLATOR_QUEUE_VERIFIED_BASE=${2:-} \
    sh -c "scripts/queue-verify.sh") > "$work/out" 2>&1
  rc=$?
}
calls_are() { diff <(printf '%s\n' "$@" | sort) <(sort "$CALLS") >> "$work/out"; }
said() { grep -qF -- "$1" "$work/out"; }
slots=packages/PercolatorSlots/Sources/a.swift ui=packages/PercolatorUI/Sources/a.swift mac=apps/mac/a.swift

# MARK: What runs

fresh $slots
queue "$main"
check "the queue runs the lanes the work reaches" $([[ $rc -eq 0 ]] && calls_are "test.sh PercolatorSlots" "test.sh PercolatorCore" "test.sh --guards"; echo $?)
: > "$CALLS"; queue "$main"
check "a rerun on the same tree runs nothing" $([[ $rc -eq 0 && ! -s "$CALLS" ]]; echo $?)
git -C "$repo" worktree add -q --detach "$work/other" HEAD
(cd "$work/other" && scripts/queue-verify.sh) > "$work/out" 2>&1; rc=$?
check "another worktree uses the same results" $([[ $rc -eq 0 && ! -s "$CALLS" ]]; echo $?)
git -C "$repo" worktree remove --force "$work/other"
FAKE_XCODE=28.0 queue "$main"
check "another Xcode doesn't use them" $([[ $rc -eq 0 && $(grep -c . "$CALLS") -eq 3 ]]; echo $?)

# The queue's own folder (#1603); without one (an older Percolator), every case above and below.
common=$(g rev-parse --path-format=absolute --git-common-dir)
mkdir "$work/cache"; reset
PERCOLATOR_QUEUE_CACHE="$work/cache" queue "$main"
check "with a folder from the queue, a session's results don't count" $([[ $rc -eq 0 && $(grep -c . "$CALLS") -eq 3 ]]; echo $?)
rm -rf "$common/ptr-verify"; : > "$CALLS"
PERCOLATOR_QUEUE_CACHE="$work/cache" queue "$main"
check "... its own do, and nothing goes to the git folder" $([[ $rc -eq 0 && ! -s "$CALLS" && ! -e "$common/ptr-verify" ]]; echo $?)
(cd "$repo" && PERCOLATOR_QUEUE_CACHE="$work/cache" scripts/queue-verify.sh) > "$work/out" 2>&1; rc=$?
check "outside the queue the variable is ignored" $([[ $rc -eq 0 && $(grep -c . "$CALLS") -eq 3 && -d "$common/ptr-verify" ]]; echo $?)
change $slots; reset; queue "$main"
check "a changed file is another tree: everything runs again" $([[ $rc -eq 0 && $(grep -c . "$CALLS") -eq 3 ]]; echo $?)

fresh docs/a.md
queue "$main"
check "nothing to check passes" $([[ $rc -eq 0 && ! -s "$CALLS" ]] && said "nothing to check"; echo $?)

fresh
everything=("test.sh PercolatorProtocol" "test.sh PercolatorSlots" "test.sh PercolatorCore" "test.sh PercolatorClient" "test.sh PercolatorUI"
  "test.sh ProjectFormatCheck" "test.sh --host" "test.sh --mac" "test.sh --ios" "website.sh build" "test-thing.sh ")
queue "$main"
check "base == head: main alone is checked with everything" $([[ $rc -eq 0 ]] && calls_are "${everything[@]}"; echo $?)
reset; queue "$main"
check "base == head: stored results don't count" $([[ $rc -eq 0 ]] && calls_are "${everything[@]}"; echo $?)
reset; echo 'echo "error: broken"; exit 1' | fake test.sh_--mac
queue "$main"
check "base == head: a broken main fails" $([[ $rc -eq 1 ]] && said "error: broken"; echo $?)
reset; queue "$main" "$main"
check "base == head with a verified base: still everything" $([[ $rc -eq 0 ]] && calls_are "${everything[@]}"; echo $?)

# The verified base: main moved from $main to $moved; the work was checked on $main.
fresh $ui; moved=$(g rev-parse HEAD)
change $mac; reset
queue "$moved" "$main"
check "a verified base: only what both sides reach" $([[ $rc -eq 0 ]] && calls_are "test.sh --guards" "build.sh "; echo $?)
fresh docs/a.md; docs=$(g rev-parse HEAD); change $slots; reset
queue "$docs" "$main"
check "a verified base and an unrelated change on main: nothing" $([[ $rc -eq 0 && ! -s "$CALLS" ]]; echo $?)
queue "$docs" 0123456789012345678901234567890123456789
check "an unknown verified base: the whole branch" $([[ $rc -eq 0 && $(grep -c . "$CALLS") -eq 3 ]] && said "whole branch"; echo $?)
change $slots; reset; queue "$docs" "$(g rev-parse HEAD)"
check "a verified base that isn't on main's history: the whole branch" $([[ $rc -eq 0 && $(grep -c . "$CALLS") -eq 3 ]]; echo $?)

fresh .swiftlint.yml
queue "$main"
check "'all' runs as its single lanes" $([[ $rc -eq 0 ]] && calls_are "${everything[@]:0:9}"; echo $?)
reset; rm "$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)"/ptr-verify/*/PercolatorUI
queue "$main"
check "so a rerun runs only the one without a result" $([[ $rc -eq 0 ]] && calls_are "test.sh PercolatorUI"; echo $?)

# MARK: Failures and resuming

fresh $slots
echo 'echo "Core.swift:3:1: error: no such thing"; exit 1' | fake test.sh_PercolatorCore
PERCOLATOR_VERIFY_JOBS=1 queue "$main"
check "a build error fails, isn't run again and starts no other lane" $([[ $rc -eq 1 ]] && calls_are "test.sh PercolatorSlots" "test.sh PercolatorCore" && said "error: no such thing"; echo $?)
log=$(sed -n 's/.*Whole log: //p' "$work/out")
check "its whole log is kept" $([[ -f "$log" ]] && grep -q "no such thing" "$log"; echo $?)
reset; queue "$main"
check "the rerun resumes: passed lanes stay, the failed one runs" $([[ $rc -eq 0 ]] && calls_are "test.sh PercolatorCore" "test.sh --guards"; echo $?)

fresh $slots
echo 'exit 75' | fake test.sh_PercolatorCore
queue "$main"
check "the build queue gave up: 75" $([[ $rc -eq 75 ]]; echo $?)
echo 'exit 1' | fake test.sh_PercolatorSlots
rm -rf "$(g rev-parse --path-format=absolute --git-common-dir)/ptr-verify"
queue "$main"
check "a failure beside it wins over 75" $([[ $rc -eq 1 ]]; echo $?)
fresh $slots
echo 'echo "hang report"; exit 124' | fake test.sh_PercolatorCore
queue "$main"
check "a hung run fails and isn't run again" $([[ $rc -eq 1 && $(grep -c "PercolatorCore" "$CALLS") -eq 1 ]]; echo $?)
fresh scripts/thing.sh
echo 'exit 75' | fake test-thing.sh_
queue "$main"
check "75 from a script test is a failure" $([[ $rc -eq 1 ]]; echo $?)
fresh website/a.md
echo 'exit 75' | fake website.sh_build
queue "$main"
check "75 from the website build is a failure" $([[ $rc -eq 1 && $(grep -c . "$CALLS") -eq 1 ]]; echo $?)
fresh $slots
echo 'report; kill -9 $PPID' | fake test.sh_PercolatorCore
queue "$main"
check "a lane that dies without a status fails" $([[ $rc -ne 0 && $rc -ne 75 ]]; echo $?)

fresh $slots
echo 'printf "a.swift:1:1: error: first\n\377\376\nb.swift:1:1: error: second\n"; exit 1' | fake test.sh_PercolatorCore
queue "$main"
check "an invalid character doesn't cut the report off" $([[ $rc -eq 1 ]] && said "error: second"; echo $?)
fresh $slots
echo 'echo $$ >> "$CONTROL/pids"; sleep 300 & echo $! >> "$CONTROL/pids"; wait' | tee "$CONTROL/test.sh_PercolatorCore" "$CONTROL/test.sh_PercolatorSlots" > /dev/null
(cd "$repo" && exec scripts/queue-verify.sh) > "$work/out" 2>&1 & script=$!
for _ in $(seq 100); do [[ $(grep -c . "$CONTROL/pids" 2> /dev/null) -eq 4 ]] && break; sleep 0.1; done
kill -TERM $script; wait $script; rc=$?
alive() { local pid; while read -r pid; do ! kill -0 "$pid" 2> /dev/null || return 0; done < "$CONTROL/pids"; return 1; }
for _ in $(seq 50); do alive || break; sleep 0.1; done
check "stopped: exit 143, and nothing of its lanes goes on" $([[ $rc -eq 143 && $(grep -c . "$CONTROL/pids") -eq 4 ]] && ! alive; echo $?)

# MARK: The test report

no_result() { [[ ! -e "$(g rev-parse --path-format=absolute --git-common-dir)/ptr-verify/$(g rev-parse 'HEAD^{tree}')"-*/"$1" ]]; }
# report_case <name> <what the lane does> [what it says]: exit 0 all the same, and must fail without a second run.
report_case() {
  fresh $slots
  echo "$2" | fake test.sh_PercolatorSlots
  queue "$main"
  check "$1" $([[ $rc -eq 1 && $(grep -c "PercolatorSlots" "$CALLS") -eq 1 ]] && no_result PercolatorSlots && said "${3:-no proof that its tests ran}"; echo $?)
}
report_case "exit 0 without a report line (an older xcslot, no shims) is no pass" ':' "no test report"
report_case "... nor with an empty report" ': > "$XCSLOT_TEST_REPORT"' "no test report"
report_case "a report that isn't proven" 'report ".proven = false | .reason = \"no test ran\""' "no test ran"
report_case "... or says so in another way" 'report ".proven = \"true\""'
report_case "a report without proven" 'report "del(.proven)"'
report_case "a proven report without a test" 'report ".testCount = 0"'
report_case "a proven report of another exit" 'report ".exit = 1"'
report_case "a proven report with a failed test that isn't flaky" 'report ".failedTests = [\"A/b()\"]"'
report_case "a proven report of another tool" 'tool=xcodebuild; report'
report_case "another kind of line" 'report ".kind = \"other\""'
report_case "a proven line and one that isn't" 'report; report ".proven = false"'
report_case "two proven lines: one of them isn't this run's" 'report; report'
report_case "a cut-off report" 'report; printf "{\"api\":" >> "$XCSLOT_TEST_REPORT"'
report_case "a proven report, but the lane fails" 'report; echo "does not build for iOS"; exit 1' "does not build for iOS"
fresh $mac
echo ':' | fake test.sh_--mac
queue "$main"
check "Mac: exit 0 without a report line is no pass" $([[ $rc -eq 1 ]] && said "no test report"; echo $?)
fresh $mac
echo ':' | fake test.sh_--guards
queue "$main"
check "guards: exit 0 without a report line is no pass" $([[ $rc -eq 1 ]] && said "no test report"; echo $?)

# MARK: Package flakes, through the real shims

flakes="$(g rev-parse --path-format=absolute --git-common-dir)/ptr-verify/flakes.log"
swift_runs() { grep -c "^swift test" "$CALLS"; }
fresh $slots; rm -f "$flakes"
echo 'shims' | fake test.sh_PercolatorSlots
echo 'good' | fake run.1
queue "$main"
check "a passing run through the shims passes, run once" $([[ $rc -eq 0 && $(swift_runs) -eq 1 && ! -e "$flakes" ]]; echo $?)
fresh $slots
echo 'shims' | fake test.sh_PercolatorSlots
echo 'flaky_run; failed' | fake run.1; echo 'retried' | fake run.2; echo 'echo "iOS build" >> "$CALLS"' | fake ios
queue "$main"
check "a failed suite that then passes is a flake: only its suite runs again, then the iOS build" $([[ $rc -eq 0 ]] && calls_are \
  "test.sh PercolatorSlots" "swift test --package-path packages/PercolatorSlots" 'swift test --filter ^SlotsTests\.Outer\/Inner\/ --package-path packages/PercolatorSlots' \
  "iOS build" "test.sh PercolatorCore" "test.sh --guards"; echo $?)
check "the flake is printed and logged" $(said "flaky: SlotsTests.Outer/Inner/bad(_:)" && grep -q "PercolatorSlots SlotsTests.Outer/Inner/bad(_:)" "$flakes"; echo $?)

# package_case <name> <swift test runs wanted> <what it says> <first run> <second run> [iOS build]: must fail, for that reason.
package_case() {
  fresh $slots
  echo 'shims' | fake test.sh_PercolatorSlots
  echo "$4" | fake run.1; echo "$5" | fake run.2; [[ -z "${6:-}" ]] || echo "$6" | fake ios
  queue "$main"
  check "$1" $([[ $rc -eq 1 && $(swift_runs) -eq $2 ]] && no_result PercolatorSlots && said "$3"; echo $?)
}
unproven="the second run doesn't show every failed test passing"
unfinished="a test target did not finish"
package_case "failing twice fails" 2 "the second run of the failed suites failed too" 'flaky_run; failed' 'flaky_run; failed'
package_case "a second run without any test is no pass" 2 "$unproven" 'flaky_run; failed' 'passed'
package_case "a second run without the failed test is no pass" 2 "$unproven" 'flaky_run; failed' 'good'
package_case "a second run that exits 0 with a failure is no pass" 2 "$unproven" 'flaky_run; failed' 'flaky_run; passed'
package_case "a second run that doesn't finish is no pass" 2 "$unproven" 'flaky_run; failed' 'started; ran "$bad" "bad(_:)"; passed'
package_case "a second run that cancels the failed test is no pass" 2 "$unproven" 'flaky_run; failed' 'started; ran "$bad" "bad(_:)" cancelled; ended; passed'
package_case "a failing iOS build after a flake" 2 "does not build for iOS" 'flaky_run; failed' 'retried' 'echo "does not build for iOS"; false'
package_case "a crash (tests that never ran) isn't run again" 1 "$unfinished" 'started; ran "$bad" "bad(_:)" bad; failed' 'retried'
package_case "a crash in the second of two test targets isn't run again" 1 "$unfinished" 'flaky_run; started; failed' 'retried'
package_case "a crash that exits 0 is no pass" 1 "$unfinished" 'good; started' 'good'
package_case "a target that never started isn't run again" 1 "nothing says which tests of OtherTests" 'flaky_run; failed "OtherTests (Swift Testing)"' 'retried'
package_case "a target that XCTest lists as failed isn't explained by a Swift Testing failure" 1 "nothing says which tests of SlotsTests (XCTest)" 'flaky_run; failed "SlotsTests (XCTest)"' 'retried'
package_case "an issue that belongs to no test isn't run again" 1 "an issue belongs to no test" 'flaky_run; issue "" true false; failed' 'retried'
package_case "a cut-off event stream isn't run again" 1 "its event stream is cut off" 'flaky_run; printf "{\"kind\":" >> "$stream"; failed' 'retried'
package_case "more than 10 failed suites aren't run again" 1 "11 suites failed" 'started; for i in 1 2 3 4 5 6 7 8 9 10 11; do ran "SlotsTests.S$i/bad()/t.swift:$i:4" "bad()" bad; done; ended; failed' 'retried'
package_case "a build error isn't run again" 1 "error: no such thing" 'echo "a.swift:1:1: error: no such thing"; exit 1' 'retried'
package_case "a hung run isn't run again" 1 "hang report" 'flaky_run; echo "hang report"; exit 124' 'retried'
package_case "exit 0 without an event stream is no pass" 1 "no test ran" 'passed' 'good'
package_case "exit 0 without any test is no pass" 1 "no test ran" 'started; ended; passed' 'good'
package_case "exit 0 with a failed test is no pass" 1 "exit 0 with failed tests" 'flaky_run; passed' 'good'
# A failed test is known, so never 75 (nothing failed).
package_case "the build queue gives up on the second run: a failure" 2 "exit 75" 'flaky_run; failed' 'exit 75'
fresh $slots
echo 'shims' | fake test.sh_PercolatorSlots; echo 'exit 75' | fake run.1
queue "$main"
check "the build queue gives up on the first run: 75" $([[ $rc -eq 75 && $(swift_runs) -eq 1 ]]; echo $?)
fresh $slots
echo 'shims' | fake test.sh_PercolatorSlots
echo 'started; ran "SlotsTests.free()/t.swift:1:2" "free()" bad; ended; failed' | fake run.1
echo 'started; ran "SlotsTests.free()/t.swift:1:2" "free()"; ended; passed' | fake run.2
queue "$main"
check "a test outside a suite runs again alone" $([[ $rc -eq 0 ]] && grep -qF -- '--filter ^SlotsTests\.free\(\)\/' "$CALLS"; echo $?)

# MARK: App flakes, through the real shims

xcode_runs() { grep -c "^xcodebuild.* test-without-building" "$CALLS"; }
# mac_case <name> <wanted exit> <test runs wanted> <what it says> <first run> <second run>
mac_case() {
  fresh $mac
  echo 'shims' | fake test.sh_--mac; echo "$5" | fake run.1; echo "$6" | fake run.2
  queue "$main"
  check "$1" $([[ $rc -eq $2 && $(xcode_runs) -eq $3 ]] && said "$4" && { [[ $rc -eq 0 ]] || no_result --mac; }; echo $?)
}
failed_app='app Failed "Outer/bad()"; exit 65' passed_app='app Passed "Outer/bad()"'
mac_case "Mac: a passing run passes, run once" 0 1 "--mac passed" "$passed_app" ''
mac_case "Mac: a failed suite that then passes is a flake" 0 2 "flaky: PercolatorMacTests/Outer/bad()" "$failed_app" "$passed_app"
check "... only its suite ran again" $(grep "^xcodebuild" "$CALLS" | tail -1 | grep -qF -- "-only-testing:PercolatorMacTests/Outer " && ! grep "^xcodebuild" "$CALLS" | tail -1 | grep -qE -- "-only-testing:PercolatorMacTests( |$)"; echo $?)
mac_case "Mac: failing twice fails" 1 2 "the second run of the failed suites failed too" "$failed_app" "$failed_app"
mac_case "Mac: a second run without any test is no pass" 1 2 "XCSLOT_RERUN_FAILED" "$failed_app" 'app Passed'
mac_case "Mac: a second run without the failed test is no pass" 1 2 "$unproven" "$failed_app" 'app Passed "Fine/ok()"'
mac_case "Mac: a crash isn't run again" 1 1 "a test crashed" 'app Failed "Outer/bad()" "Crash: x"; exit 65' "$passed_app"
mac_case "Mac: a relaunched test host is no pass" 1 1 "relaunched" 'echo "Restarting after unexpected exit, crash, or test timeout"; '"$passed_app" "$passed_app"
mac_case "Mac: ... nor in the second run" 1 2 "relaunched" "$failed_app" 'echo "Restarting after unexpected exit, crash, or test timeout"; '"$passed_app"
mac_case "Mac: a build error (no result bundle) isn't run again" 1 1 "error: x" 'echo "error: x"; exit 65' "$passed_app"
mac_case "Mac: exit 0 without any test is no pass" 1 1 "no test ran" 'app Passed' "$passed_app"
mac_case "Mac: exit 0 without a result bundle is no pass" 1 1 "result bundle" ':' "$passed_app"
mac_case "Mac: a warning in a flaky run fails" 1 2 "warnings (this repo allows none)" "echo \"$repo/$ui:3:5: warning: unused\"; $failed_app" "$passed_app"

# MARK: Warnings

app_case() { # <name> <wanted exit> <run>
  fresh $mac
  echo "$3" | fake test.sh_--mac
  queue "$main"
  check "$1" $([[ $rc -eq $2 ]]; echo $?)
}
app_case "Mac: a warning in this repo's code fails" 1 'default; echo "$PWD/packages/PercolatorUI/Sources/a.swift:3:5: warning: unused"'
check "... and is shown" $(said "a.swift:3:5: warning: unused"; echo $?)
app_case "Mac: a dependency's or a tool's warning doesn't" 0 'default; echo "/x/DerivedData/P/SourcePackages/checkouts/y/packages/a.c:3:5: warning: unused"; echo "warning: Metadata extraction skipped"'
touch -t 202101010000 "$work/build"
# As a real build: the file warns only when it changed since the last one.
app_case "Mac: a warning, then the same tree again" 1 'default; echo "$PWD/packages/PercolatorUI/Sources/a.swift:3:5: warning: unused"; touch -t 202001010000 "$PWD/packages/PercolatorUI/Sources/a.swift"'
check "... the file is newer than the build, so it compiles and warns again" $([[ "$repo/packages/PercolatorUI/Sources/a.swift" -nt "$work/build" && -z "$(g status --porcelain)" ]]; echo $?)
app_case "Mac: a warning before a build error" 1 'echo "$PWD/packages/PercolatorUI/Sources/a.swift:3:5: warning: unused"; touch -t 202001010000 "$PWD/packages/PercolatorUI/Sources/a.swift"; exit 65'
check "... is kept too" $([[ "$repo/packages/PercolatorUI/Sources/a.swift" -nt "$work/build" ]]; echo $?)

app_case "Mac: an invalid character on a warning's line doesn't hide it" 1 'default; printf "%s/apps/mac/a.swift:3:5: warning: unused \377\376\n" "$PWD"'
fresh $mac
echo 'echo "$PWD/$ui_file:3:5: warning: unused"; touch -t 202001010000 "$PWD/$ui_file"; echo x > "$CONTROL/warned"; sleep 300' | fake test.sh_--mac
(cd "$repo" && export ui_file=$ui && exec scripts/queue-verify.sh) > "$work/out" 2>&1 & script=$!
for _ in $(seq 100); do [[ -e "$CONTROL/warned" ]] && break; sleep 0.1; done
kill -TERM $script; wait $script; rc=$?
check "Mac: a warning before the run is stopped is kept" $([[ $rc -eq 143 && "$repo/$ui" -nt "$work/build" ]]; echo $?)
fresh $slots
echo 'default; echo "$PWD/packages/PercolatorSlots/Sources/a.swift:3:5: warning: x"; touch -t 202001010000 "$PWD/packages/PercolatorSlots/Sources/a.swift"' | fake test.sh_PercolatorSlots
queue "$main"
check "a package lane's files are never touched" $([[ $rc -eq 0 && ! "$repo/$slots" -nt "$work/build" ]]; echo $?)

fresh packages/PercolatorCore/Package.swift
echo 'echo "$PWD/apps/mac/a.swift:3:5: warning: unused"' | fake build.sh_
queue "$main"
check "build:--mac: a warning fails" $([[ $rc -eq 1 ]] && grep -q "^build.sh" "$CALLS"; echo $?)

fresh scripts/thing.sh
echo 'exit 1' | fake test-thing.sh_.1
queue "$main"
check "a script test runs once more as a whole" $([[ $rc -eq 0 && $(grep -c "test-thing.sh" "$CALLS") -eq 2 ]] && said "flaky"; echo $?)
fresh scripts/thing.sh
echo 'exit 1' | fake test-thing.sh_
queue "$main"
check "failing twice fails" $([[ $rc -eq 1 && $(grep -c "test-thing.sh" "$CALLS") -eq 2 ]]; echo $?)

# MARK: The checkout and its environment

fresh $slots
echo 'default; echo changed > docs/a.md' | fake test.sh_PercolatorCore
queue "$main"
check "a lane that changes a tracked file: no pass" $([[ $rc -eq 1 ]] && said "docs/a.md"; echo $?)
g checkout -q -- docs/a.md; reset; queue "$main"
check "... and its result wasn't stored" $([[ $rc -eq 0 ]] && grep -q "test.sh PercolatorCore" "$CALLS"; echo $?)
echo x > "$repo/docs/new.md"; queue "$main"
check "an uncommitted file: exit 2, nothing runs" $([[ $rc -eq 2 ]] && said "docs/new.md"; echo $?)
rm "$repo/docs/new.md"; echo x > "$repo/x.ignored"; queue "$main"
check "an ignored file is fine" $([[ $rc -eq 0 ]]; echo $?)
rm "$repo/x.ignored"
(cd "$repo" && PERCOLATOR_QUEUE_BASE=$main PERCOLATOR_QUEUE_HEAD=$main scripts/queue-verify.sh) > "$work/out" 2>&1; rc=$?
check "another commit checked out than the one to land: exit 2" $([[ $rc -eq 2 ]]; echo $?)
(cd "$repo" && PERCOLATOR_QUEUE_HEAD=$(git rev-parse HEAD) scripts/queue-verify.sh) > "$work/out" 2>&1; rc=$?
check "a head without a base: exit 2" $([[ $rc -eq 2 ]]; echo $?)
other=$(g commit-tree -m other 'HEAD^{tree}'); queue "$other"
check "a base that isn't an ancestor: exit 2" $([[ $rc -eq 2 ]]; echo $?)
fresh $slots
printf '#!/bin/sh\nexit 2\n' > "$repo/scripts/affected-packages.sh"; g commit -qam "broken lanes"
queue "$main"
check "lanes that can't be listed: exit 2, never a pass" $([[ $rc -eq 2 ]]; echo $?)
check "no lane saw the queue's environment, and only the test lanes the shims' switches" $(! grep -qE "leaked|asked for" "$work/all-calls"; echo $?)

# MARK: In a session

fresh $slots; session
check "in a session: against the merge-base with origin/main" $([[ $rc -eq 0 && $(grep -c . "$CALLS") -eq 3 ]]; echo $?)
(cd "$repo" && scripts/verified-tree.sh check) > "$work/out" 2>&1
check "it records the verified tree" $?
fresh $ui; (cd "$repo" && scripts/verified-tree.sh record) > /dev/null; session
check "a verified tree isn't checked again" $([[ $rc -eq 0 && ! -s "$CALLS" ]]; echo $?)
change release-notes/1.txt; session
check "but its release notes are (the record leaves them out)" $([[ $rc -eq 0 ]] && calls_are "website.sh build"; echo $?)
queue "$main"
check "the queue never trusts that record" $([[ $rc -eq 0 ]] && grep -q "PercolatorUI" "$CALLS"; echo $?)
fresh $ui; moved=$(g rev-parse HEAD); change $mac; reset
g update-ref refs/remotes/origin/main "$moved"; session --verified-base "$main"
check "--verified-base after a rebase by hand" $([[ $rc -eq 0 ]] && calls_are "test.sh --guards" "build.sh "; echo $?)
g update-ref refs/remotes/origin/main "$main"
session --bogus
check "an unknown argument: exit 2" $([[ $rc -eq 2 ]]; echo $?)

# This repo's config names the queue's scripts.
for key in verify landed; do
  command=$(sed -nE "s/.*\"mergeQueue\".*\"$key\": \"([^\"]+)\".*/\\1/p" "$here/../../.percolator.json")
  echo "$key: $command" > "$work/out"
  check ".percolator.json mergeQueue.$key is a script of this repo" $([[ -n "$command" && -x "$here/../../$command" ]]; echo $?)
done

echo "queue-verify: $failures failures"
[[ $failures -eq 0 ]]
