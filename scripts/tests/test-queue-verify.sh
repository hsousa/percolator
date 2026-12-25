#!/usr/bin/env bash
# Tests for scripts/queue-verify.sh (the merge queue's verify command, #1594) in a throwaway git repo with the real
# affected-packages.sh and verified-tree.sh, and fakes for the lanes' commands (test.sh, build.sh, website.sh, xcrun).
# The event streams and result bundles are cut from real `swift test` (6.4) and `xcodebuild` (27) output.
# Run: scripts/tests/test-queue-verify.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
work=$(cd -- "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null PERCOLATOR_VERIFY_POLL=0.05
unset PERCOLATOR_QUEUE_BASE PERCOLATOR_QUEUE_HEAD PERCOLATOR_QUEUE_VERIFIED_BASE PERCOLATOR_QUEUE_CACHE PERCOLATOR_VERIFY_JOBS
export CONTROL="$work/control" CALLS="$work/calls"
mkdir -p "$CONTROL" "$work/bin"
export PATH="$work/bin:$PATH"
failures=0
check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out" "$CALLS"; fi
}

# MARK: Fakes

# A fake lane command: logs its call, then sources $CONTROL/<name>.<nth call>, else $CONTROL/<name>, else passes.
cat > "$work/fake.sh" << 'FAKE'
name=$1; shift
stream="" bundle="" previous=""
for argument in "$@"; do
  case "$previous" in --event-stream-output-path) stream=$argument ;; -resultBundlePath) bundle=$argument ;; esac
  previous=$argument
done
echo "$name $*" | sed -E 's# (--event-stream-output-path|-resultBundlePath) [^ ]+##' >> "$CALLS"
[[ -z "${PERCOLATOR_QUEUE_BASE+x}${PERCOLATOR_QUEUE_HEAD+x}${PERCOLATOR_QUEUE_VERIFIED_BASE+x}${PERCOLATOR_QUEUE_CACHE+x}" ]] || echo "leaked the queue's environment" >> "$CALLS"
started() { echo '{"kind":"event","payload":{"kind":"runStarted"}}' >> "$stream"; }
ended() { echo '{"kind":"event","payload":{"kind":"runEnded"}}' >> "$stream"; }
# ran <id> <name> [bad|known|warning]
ran() {
  local tail=${1##*/}
  printf '{"kind":"test","payload":{"id":"%s","kind":"function","name":"%s"}}\n' "$1" "$2" >> "$stream"
  case "${3:-}" in
    bad) printf '{"kind":"event","payload":{"kind":"issueRecorded","testID":"%s","issue":{"isFailure":true,"isKnown":false}}}\n' "$1" >> "$stream" ;;
    known) printf '{"kind":"event","payload":{"kind":"issueRecorded","testID":"%s","issue":{"isFailure":false,"isKnown":true}}}\n' "$1" >> "$stream" ;;
  esac
  printf '{"kind":"event","payload":{"kind":"testEnded","testID":"%s"}}\n' "$1" >> "$stream"
}
good() { started; ran 'SlotsTests.Fine/ok()/f.swift:1:2' 'ok()'; ended; }
flaky_run() { started; ran 'SlotsTests.Fine/ok()/f.swift:1:2' 'ok()' known; ran 'SlotsTests.Outer/Inner/bad(_:)/t.swift:7:4' 'bad(_:)' bad; ended; }
retried() { started; ran 'SlotsTests.Outer/Inner/bad(_:)/t.swift:7:4' 'bad(_:)'; ended; }
# result <Passed|Failed> <failures json> <test cases json>
result() {
  mkdir -p "$bundle"
  printf '{"result":"%s","totalTestCount":%s,"failedTests":%s,"testFailures":%s}' "$1" "$(jq length <<< "$3")" "$(jq length <<< "$2")" "$2" > "$bundle/summary.json"
  printf '{"testNodes":[{"nodeType":"Test Plan","result":"%s","children":%s}]}' "$1" "$3" > "$bundle/tests.json"
}
app_failure='[{"failureText":"Expectation failed: 1 == 2","targetName":"PercolatorMacTests","testIdentifierString":"Outer/bad()"}]'
default() {
  [[ -z "$stream" ]] || good
  [[ -z "$bundle" ]] || result Passed '[]' '[{"nodeIdentifier":"Fine/ok()","result":"Passed"}]'
}
key=$(tr '/ :' '___' <<< "$name $1")
nth=$(($(cat "$CONTROL/.count.$key" 2> /dev/null || echo 0) + 1))
echo "$nth" > "$CONTROL/.count.$key"
if [[ -f "$CONTROL/$key.$nth" ]]; then source "$CONTROL/$key.$nth"
elif [[ -f "$CONTROL/$key" ]]; then source "$CONTROL/$key"
else default; fi
exit 0
FAKE
cat > "$work/bin/xcrun" << 'FAKE'
#!/usr/bin/env bash
# xcrun xcresulttool get test-results <summary|tests> --path <bundle> --compact
cat "$6/$4.json"
FAKE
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
reset() { rm -rf "$CONTROL"; mkdir -p "$CONTROL"; : > "$CALLS"; }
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
echo 'good; kill -9 $PPID' | fake test.sh_PercolatorCore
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

# MARK: Package flakes

flakes="$(g rev-parse --path-format=absolute --git-common-dir)/ptr-verify/flakes.log"
fresh $slots; rm -f "$flakes"
echo 'flaky_run; exit 1' | fake test.sh_PercolatorSlots.1
echo 'retried' | fake test.sh_PercolatorSlots.2
queue "$main"
check "a failed suite that then passes is a flake: its suite, then the build" $([[ $rc -eq 0 ]] && calls_are "test.sh PercolatorSlots" \
  'test.sh PercolatorSlots --filter ^SlotsTests\.Outer\/Inner\/' "test.sh PercolatorSlots --build" "test.sh PercolatorCore" "test.sh --guards"; echo $?)
check "the flake is printed and logged" $(said "flaky: SlotsTests.Outer/Inner/bad(_:)" && grep -q "PercolatorSlots SlotsTests.Outer/Inner/bad(_:)" "$flakes"; echo $?)

# package_case <name> <first run> <second run> [third (build)]: must fail.
package_case() {
  fresh $slots
  echo "$2" | fake test.sh_PercolatorSlots.1; echo "$3" | fake test.sh_PercolatorSlots.2; echo "${4:-}" | fake test.sh_PercolatorSlots.3
  queue "$main"
  check "$1" $([[ $rc -eq 1 && ! -e "$(g rev-parse --path-format=absolute --git-common-dir)/ptr-verify/$(g rev-parse 'HEAD^{tree}')"-*/PercolatorSlots ]]; echo $?)
}
runs() { grep -c "^test.sh PercolatorSlots" "$CALLS"; }
package_case "failing twice fails" 'flaky_run; exit 1' 'flaky_run; exit 1'
package_case "a second run without any test is no pass" 'flaky_run; exit 1' ''
package_case "a second run without the failed test is no pass" 'flaky_run; exit 1' 'good'
package_case "a second run that exits 0 with a failure is no pass" 'flaky_run; exit 1' 'flaky_run'
package_case "a second run that doesn't finish is no pass" 'flaky_run; exit 1' 'started; ran "SlotsTests.Outer/Inner/bad(_:)/t.swift:7:4" "bad(_:)"'
package_case "a failing iOS build the failed run hid" 'flaky_run; exit 1' 'retried' 'echo "does not build for iOS"; exit 1'
package_case "a crash: tests that never ran" 'started; ran "SlotsTests.Outer/bad()/t.swift:7:4" "bad()" bad; exit 1' 'retried'
check "... isn't run again" $([[ $(runs) -eq 1 ]]; echo $?)
package_case "a crash in the second of two test targets" 'flaky_run; started; exit 1' 'retried'
check "... isn't run again" $([[ $(runs) -eq 1 ]]; echo $?)
package_case "a target that never started" 'flaky_run; echo "  - OtherTests (Swift Testing)"; exit 1' 'retried'
check "... isn't run again" $([[ $(runs) -eq 1 ]]; echo $?)
package_case "an issue that belongs to no test" 'flaky_run; echo "{\"kind\":\"event\",\"payload\":{\"kind\":\"issueRecorded\",\"issue\":{\"isFailure\":true,\"isKnown\":false}}}" >> "$stream"; exit 1' 'retried'
check "... isn't run again" $([[ $(runs) -eq 1 ]]; echo $?)
package_case "a cut-off event stream" 'flaky_run; printf "{\"kind\":" >> "$stream"; exit 1' 'retried'
package_case "more than 10 failed suites" 'started; for i in 1 2 3 4 5 6 7 8 9 10 11; do ran "SlotsTests.S$i/bad()/t.swift:$i:4" "bad()" bad; done; ended; exit 1' 'retried'
check "... aren't run again" $([[ $(runs) -eq 1 ]]; echo $?)
package_case "exit 0 without an event stream is no pass" ':' 'good'
package_case "exit 0 without any test is no pass" 'started; ended' 'good'
package_case "exit 0 with a failed test is no pass" 'flaky_run' 'good'
fresh $slots
echo 'flaky_run; exit 1' | fake test.sh_PercolatorSlots.1; echo 'exit 75' | fake test.sh_PercolatorSlots.2
queue "$main"
check "the build queue gives up on the second run: 75" $([[ $rc -eq 75 ]]; echo $?)
fresh $slots
echo 'started; ran "SlotsTests.free()/t.swift:1:2" "free()" bad; ended; exit 1' | fake test.sh_PercolatorSlots.1
echo 'started; ran "SlotsTests.free()/t.swift:1:2" "free()"; ended' | fake test.sh_PercolatorSlots.2
queue "$main"
check "a test outside a suite runs again alone" $([[ $rc -eq 0 ]] && grep -qF -- '--filter ^SlotsTests\.free\(\)\/' "$CALLS"; echo $?)

# MARK: App flakes and warnings

app_case() { # <name> <wanted exit> <first run> <second run>
  fresh $mac
  echo "$3" | fake test.sh_--mac.1; echo "$4" | fake test.sh_--mac.2
  queue "$main"
  check "$1" $([[ $rc -eq $2 ]]; echo $?)
}
failed_app='result Failed "$app_failure" "[{\"nodeIdentifier\":\"Outer/bad()\",\"result\":\"Failed\"}]"; exit 65'
passed_app='result Passed "[]" "[{\"nodeIdentifier\":\"Outer/bad()\",\"result\":\"Passed\"}]"'
app_case "Mac: a failed suite that then passes is a flake" 0 "$failed_app" "$passed_app"
check "... only its suite ran again" $(calls_are "test.sh --guards" "test.sh --mac" "test.sh --mac -only-testing:PercolatorMacTests/Outer"; echo $?)
app_case "Mac: failing twice fails" 1 "$failed_app" "$failed_app"
app_case "Mac: a second run without any test is no pass" 1 "$failed_app" 'result Passed "[]" "[]"'
app_case "Mac: a second run without the failed test is no pass" 1 "$failed_app" 'default'
app_case "Mac: a crash isn't run again" 1 'app_failure=${app_failure/Expectation failed/Crash}; '"$failed_app" "$passed_app"
check "... one run" $([[ $(grep -c -- "--mac" "$CALLS") -eq 1 ]]; echo $?)
app_case "Mac: a build error (no result bundle) isn't run again" 1 'echo "error: x"; exit 65' "$passed_app"
check "... one run" $([[ $(grep -c -- "--mac" "$CALLS") -eq 1 ]]; echo $?)
app_case "Mac: exit 0 without any test is no pass" 1 'result Passed "[]" "[]"' 'default'
app_case "Mac: a warning in this repo's code fails" 1 'default; echo "$PWD/packages/PercolatorUI/Sources/a.swift:3:5: warning: unused"' 'default'
check "... and is shown" $(said "a.swift:3:5: warning: unused"; echo $?)
app_case "Mac: a dependency's or a tool's warning doesn't" 0 'default; echo "/x/DerivedData/P/SourcePackages/checkouts/y/packages/a.c:3:5: warning: unused"; echo "warning: Metadata extraction skipped"' 'default'
touch -t 202101010000 "$work/build"
# As a real build: the file warns only when it changed since the last one.
app_case "Mac: a warning, then the same tree again" 1 'default; echo "$PWD/packages/PercolatorUI/Sources/a.swift:3:5: warning: unused"; touch -t 202001010000 "$PWD/packages/PercolatorUI/Sources/a.swift"' ''
check "... the file is newer than the build, so it compiles and warns again" $([[ "$repo/packages/PercolatorUI/Sources/a.swift" -nt "$work/build" && -z "$(g status --porcelain)" ]]; echo $?)
app_case "Mac: a warning before a build error" 1 'echo "$PWD/packages/PercolatorUI/Sources/a.swift:3:5: warning: unused"; touch -t 202001010000 "$PWD/packages/PercolatorUI/Sources/a.swift"; exit 65' ''
check "... is kept too" $([[ "$repo/packages/PercolatorUI/Sources/a.swift" -nt "$work/build" ]]; echo $?)

app_case "Mac: an invalid character on a warning's line doesn't hide it" 1 'default; printf "%s/apps/mac/a.swift:3:5: warning: unused \377\376\n" "$PWD"' ''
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

fresh $mac
echo ':' | fake test.sh_--guards
queue "$main"
check "guards: exit 0 without any test is no pass" $([[ $rc -eq 1 ]]; echo $?)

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
check "the lanes never see the queue's environment" $(! grep -q leaked "$CALLS"; echo $?)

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
