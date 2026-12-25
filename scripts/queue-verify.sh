#!/usr/bin/env bash
# The merge queue's verify command (`mergeQueue.verify`, ADR 0061, #1594): the checks a commit must pass to land on main.
# /ptr:done runs it on the finished commit first, so the queue only checks what landed since.
#
# Usage:
#   scripts/queue-verify.sh                          the checked-out commit against its merge-base with origin/main
#   scripts/queue-verify.sh --verified-base <ref>    it passed on <ref> before a rebase without conflicts: only what main's
#                                                    commits since then and the branch can have broken together
# In the queue, from its environment: PERCOLATOR_QUEUE_BASE, PERCOLATOR_QUEUE_HEAD, PERCOLATOR_QUEUE_VERIFIED_BASE,
# PERCOLATOR_QUEUE_CACHE.
#
# Lanes (affected-packages.sh):
#   base == head         everything (main alone is checked: is main itself broken?), stored results ignored
#   a verified base      `--rebase <verified base>..<base>`
#   else                 every lane base..head reaches
# At most 2 lanes at once (PERCOLATOR_VERIFY_JOBS). After a failure no new lane starts; those running finish.
#
# A pass needs proof, not only exit 0: `swift test` and `xcodebuild` exit 0 when no test matched. Package lanes must show
# finished runs in their event stream, app lanes passed tests in their result bundle and no warning in this repo's files.
# A file only warns when it compiles, so one that warned is touched: the next run compiles it, and fails, again.
#
# Flakes: failed suites run once more. That counts only when the first run finished (a crash or a build error hides tests
# that never ran), every failure belongs to a test, at most 10 suites failed, and each failed test then ran and passed.
# A package's build, iOS included, is proven again too (`test.sh <pkg> --build`: the failed run may hide its failure).
# The shims can do this too (XCSLOT_RERUN_FAILED, #1602), but the installed ones may be older than this branch: #1606.
# Script tests and --host run once more as a whole. A hung run (124) never does. Flakes go to `flakes.log`.
#
# Results: `ptr-verify/<tree>-<toolchain>/<lane>` in $PERCOLATOR_QUEUE_CACHE, the queue's own folder for them (#1603); in a
# session, for main alone and under a Percolator without it (26.6 beta 9), in `$(git rev-parse --git-common-dir)`, shared by
# every worktree. So a rerun resumes and nothing the queue resets or replaces loses them. The key is the exact tree: any
# changed file is a new one.
# Beside them `<lane>.log` of a failed lane. Untouched for 7 days: deleted.
#
# Prints a line per lane and what failed last (the queue hands the session the end of the output). No heartbeat: the queue
# stops a command silent for 30 min unless xcslot has a job of its worktree, queued or running, which every build is.
# Exit: 0 passed, 75 could not run (the build queue gave up) and nothing failed, 1 a check failed, 2 usage, a dirty tree
# or a failing git call.
set -uo pipefail
export NO_COLOR=1

die() { echo "queue-verify: $*" >&2; exit 2; }
say() { echo "queue-verify: $*"; }

verified=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --verified-base) [[ -n "${2:-}" ]] || die "--verified-base takes a commit"; verified=$2; shift 2 ;;
    -h|--help) sed -n '2,37p' "$0"; exit 0 ;;
    *) die "unknown argument $1" ;;
  esac
done

root=$(git rev-parse --show-toplevel) && cd "$root" || die "not in a git checkout"
head=$(git rev-parse --verify --quiet 'HEAD^{commit}') || die "no commit checked out"
in_queue=0 cache=""
if [[ -n "${PERCOLATOR_QUEUE_BASE:-}${PERCOLATOR_QUEUE_HEAD:-}" ]]; then
  in_queue=1
  base=$(git rev-parse --verify --quiet "${PERCOLATOR_QUEUE_BASE:-}^{commit}") || die "PERCOLATOR_QUEUE_BASE is no commit here"
  wanted=$(git rev-parse --verify --quiet "${PERCOLATOR_QUEUE_HEAD:-}^{commit}") || die "PERCOLATOR_QUEUE_HEAD is no commit here"
  [[ "$wanted" == "$head" ]] || die "checked out ${head:0:9}, not PERCOLATOR_QUEUE_HEAD ${wanted:0:9}"
  verified=${PERCOLATOR_QUEUE_VERIFIED_BASE:-}
  cache=${PERCOLATOR_QUEUE_CACHE:-}
else
  base=$(git merge-base HEAD origin/main) || die "no merge-base with origin/main"
fi
# The lanes test the queue and this script too: none of it reaches them.
unset PERCOLATOR_QUEUE_BASE PERCOLATOR_QUEUE_HEAD PERCOLATOR_QUEUE_VERIFIED_BASE PERCOLATOR_QUEUE_CACHE
git merge-base --is-ancestor "$base" "$head" || die "${base:0:9} is not an ancestor of ${head:0:9}"

# No change the commit lacks: it would be tested and never land. (Ignored files are build output here, never read by tests.)
changes() { git status --porcelain --untracked-files=normal || echo "git status failed"; }
unclean=$(changes)
[[ -z "$unclean" ]] || die "the checkout has changes the commit lacks; commit them first:
$(head -20 <<< "$unclean")"

affected() { "$root/scripts/affected-packages.sh" "$@"; }
everything=0
if [[ "$base" == "$head" ]]; then
  everything=1
  lanes=$(affected --everything) || die "listing the lanes failed"
  [[ -n "$lanes" ]] || die "no lanes to check main with"
  say "checking ${head:0:9} alone: everything"
elif [[ $in_queue -eq 0 ]] && "$root/scripts/verified-tree.sh" check > /dev/null 2>&1; then
  # The recorded tree leaves out release-notes/ (added after the checks): only their lanes are left.
  notes=()
  names=$(git diff --name-only --no-renames "$base" "$head" -- release-notes) || die "listing the release notes failed"
  while IFS= read -r name; do [[ -z "$name" ]] || notes+=("$name"); done <<< "$names"
  lanes=$(affected -- ${notes[@]+"${notes[@]}"}) || die "listing the lanes failed"
  say "${head:0:9} is a verified tree"
elif [[ -n "$verified" ]] && since=$(git rev-parse --verify --quiet "$verified^{commit}") \
  && git merge-base --is-ancestor "$since" "$base"; then
  lanes=$(affected --base "$base" --rebase "$since..$base") || die "listing the lanes failed"
  say "${head:0:9} passed on ${since:0:9}: checking what ${since:0:9}..${base:0:9} can have broken"
else
  [[ -z "$verified" ]] || say "the verified base $verified is not on main's history: checking the whole branch"
  lanes=$(affected --range "$base..$head") || die "listing the lanes failed"
  say "checking ${base:0:9}..${head:0:9}"
fi

# `all` as the lanes it stands for, so each resumes alone. A lane another one covers is dropped.
packages=$(affected --packages) && [[ -n "$packages" ]] || die "listing the packages failed"
[[ $'\n'"$lanes"$'\n' != *$'\nall\n'* ]] || lanes="$packages"$'\n--host\n'$(grep -vx all <<< "$lanes" || true)
listed() { [[ $'\n'"$lanes"$'\n' == *$'\n'"$1"$'\n'* ]]; }
plan=()
while IFS= read -r lane; do
  case "$lane" in
    "") continue ;;
    guards) listed PercolatorProtocol && continue ;;  # its package lane runs the guard suites
    build:*) listed "${lane#build:}" && continue ;;
  esac
  [[ " ${plan[*]-} " == *" $lane "* ]] || plan+=("$lane")
done <<< "$lanes"

# MARK: Results

toolchain=$({ sw_vers -buildVersion; xcodebuild -version; } 2> /dev/null | shasum | cut -c1-8)
common=$(git rev-parse --path-format=absolute --git-common-dir) && [[ -n "$common" ]] || die "no git directory"
store="${cache:-$common}/ptr-verify"
tree=$(git rev-parse 'HEAD^{tree}') || die "no tree"
results="$store/$tree-$toolchain"
mkdir -p "$results" || die "can't write $results"
touch "$results"
find "$store" -mindepth 1 -maxdepth 1 -type d -mtime +7 -exec rm -rf {} + 2> /dev/null
work=$(mktemp -d "${TMPDIR:-/tmp}/queue-verify.XXXXXX") || die "no temporary folder"
# However the run ended (a stopped lane, a build error and a full queue hide warnings too), once no lane compiles anymore.
# Touched, not changed, so git stays clean.
keep_warnings() {
  local i file
  for ((i = 0; i < ${#plan[@]}; i++)); do
    [[ "${plan[i]}" =~ ^(build:)?--(mac|ios)$ && -f "$work/$i/log" ]] || continue
    while IFS= read -r file; do [[ ! -f "$file" ]] || touch "$file"; done \
      < <(own_warnings "$work/$i/log" | LC_ALL=C sed -E 's/:[0-9]+:([0-9]+:)? warning: .*//' | LC_ALL=C sort -u)
  done
}
trap 'keep_warnings; rm -rf "$work"' EXIT
# Stopped: so are the lanes, down to their last child. (No process groups of their own: the queue ends this script's group.)
end_tree() { # <pid>: children listed before their parent goes, or they'd be nobody's
  local child children
  children=$(pgrep -P "$1")
  kill -TERM "$1" 2> /dev/null
  for child in $children; do end_tree "$child"; done
}
end_lanes() { local lane; for lane in $(jobs -p); do end_tree "$lane"; done; }
trap 'end_lanes; exit 130' INT
trap 'end_lanes; exit 143' TERM

slug() { tr '/:' '__' <<< "$1"; }
# This tree passed the lane, or one that covers it, before.
has_passed() {
  [[ $everything -eq 0 ]] || return 1
  [[ ! -f "$results/$(slug "$1")" ]] || return 0
  case "$1" in
    build:*) has_passed "${1#build:}" ;;
    guards) has_passed PercolatorProtocol ;;
    *) return 1 ;;
  esac
}
record() { # record <lane> <note>: only while the checkout still is the commit (a lane may write into it)
  [[ -z "$(changes)" && "$(git rev-parse HEAD)" == "$head" ]] || return 0
  local file
  file="$results/$(slug "$1")"
  printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$2" > "$file.$$.tmp" && mv "$file.$$.tmp" "$file"
}

# MARK: Test evidence

# A package run's event stream (one `runStarted`/`runEnded` pair per test target). `failed_tests <stream>`: the failed
# tests' ids; fails when a run didn't finish or an issue belongs to no test.
failed_tests() {
  jq -rs '[.[] | select(.kind == "event").payload] as $events
    | ([$events[] | select(.kind == "runStarted")] | length) as $started
    | ([$events[] | select(.kind == "runEnded")] | length) as $ended
    | if $started == 0 or $started != $ended then error("a test run did not finish") else . end
    | [$events[] | select(.kind == "issueRecorded")
        | select(.issue | if has("isFailure") then .isFailure else (.isKnown | not) end)] as $issues
    | if any($issues[]; .testID == null) then error("an issue belongs to no test") else $issues | map(.testID) | unique | .[] end' "$1"
}
# has_tests <stream>: at least one test ran to its end.
has_tests() { jq -es 'any(.[]; .kind == "event" and .payload.kind == "testEnded")' "$1" > /dev/null; }
# suite_filters <stream> <ids file>: the `--filter` pattern of each failed test's suite (of the test itself outside one).
suite_filters() {
  jq -rs --rawfile ids "$2" 'def quoted: gsub("(?<c>[\\\\^$.|?*+()\\[\\]{}/])"; "\\\(.c)");
    ($ids | split("\n") | map(select(. != ""))) as $failed
    | [.[] | select(.kind == "test").payload | select(.id as $id | $failed | index($id))
        | if .kind == "suite" then .id + "/"
          else (.name // "") as $name | (.id | split("/")[:-1] | join("/")) as $test
            | ($test | rtrimstr($name)) as $suite
            | if ($suite | endswith("/")) then $suite else $test + "/" end
          end | "^" + quoted] | unique | .[]' "$1"
}
# ran_all <stream> <ids file>: every one of them ran to its end.
ran_all() {
  jq -es --rawfile ids "$2" '([.[] | select(.kind == "event").payload | select(.kind == "testEnded").testID]) as $ended
    | ($ids | split("\n") | map(select(. != ""))) as $wanted | ($wanted | length) > 0 and ($wanted - $ended == [])' "$1" > /dev/null
}
# Every target `swift test` reports as failed has a failed test in the ids (one that never started leaves no event).
targets_explained() { # <log> <ids file>
  local target
  while IFS= read -r target; do
    awk -v prefix="$target." 'index($0, prefix) == 1 { found = 1 } END { exit !found }' "$2" || return 1
  done < <(sed -nE 's/^  - ([^ ]+) \(.*\)$/\1/p' "$1")
}

# An app run's result bundle, as JSON.
bundle() { xcrun xcresulttool get test-results "$1" --path "$2" --compact 2> /dev/null; }
bundle_passed() { bundle summary "$1" | jq -e '.result == "Passed" and .totalTestCount > 0 and .failedTests == 0' > /dev/null; }
# The failed tests as `<target>/<suite…>/<test>`; fails on a crash, and when a failure isn't listed.
bundle_failed_tests() {
  bundle summary "$1" | jq -r '([.testFailures[] | .targetName + "/" + .testIdentifierString] | unique) as $failed
    | if any(.testFailures[]; .failureText | startswith("Crash:")) then error("a test crashed")
      elif ($failed | length) == 0 or ($failed | length) != .failedTests then error("a failure is not listed")
      else $failed[] end'
}
bundle_ran_all() { # <bundle> <ids file>
  bundle tests "$1" | jq -e --rawfile ids "$2" '[.. | objects | select(.result == "Passed" or .result == "Expected Failure").nodeIdentifier] as $passed
    | ($ids | split("\n") | map(select(. != "") | split("/")[1:] | join("/"))) as $wanted
    | ($wanted | length) > 0 and ($wanted - $passed == [])' > /dev/null
}
# Compiler warnings in this repo's own files.
own_warnings() ( # byte by byte: an invalid character must not read as "no warnings"
  export LC_ALL=C
  grep -aE '^/.+:[0-9]+:([0-9]+:)? warning: ' "$1" | grep -aE '/(packages|apps|tools)/' | grep -avE '/(\.build|SourcePackages|DerivedData|checkouts)/' | sort -u
)

# MARK: Lanes

# attempt <log> <command...>: runs it, its output added to the log.
attempt() { local log=$1; shift; echo "== $*" >> "$log"; "$@" >> "$log" 2>&1; }
# Lanes return 0, 75 (could not run) or anything else (failed); `why` goes to the log's end.
why() { echo "queue-verify: $2" >> "$1"; }

whole_lane() { # <dir> <command...>: once more after a failure, all of it
  local dir=$1 rc=0
  shift
  attempt "$dir/log" "$@" || rc=$?
  [[ $rc -ne 0 && $rc -ne 75 && $rc -ne 124 ]] || return $rc
  rc=0
  attempt "$dir/log" "$@" || rc=$?
  [[ $rc -ne 0 ]] || echo "$*" > "$dir/flake"
  return $rc
}

# The build queue's exit 75 is "could not run" only from what goes through it.
own_status() { local rc=0; "$@" || rc=$?; [[ $rc -ne 75 ]] || rc=1; return $rc; }

package_lane() { # <dir> <package> [lane]: the lane when it is one of the package's tests only
  local dir=$1 package=$2 lane=${3:-$2} rc=0 pattern
  attempt "$dir/log" scripts/test.sh "$lane" --event-stream-output-path "$dir/first.jsonl" || rc=$?
  if [[ $rc -eq 0 ]]; then
    failed_tests "$dir/first.jsonl" > "$dir/failed" 2>> "$dir/log" && [[ ! -s "$dir/failed" ]] && has_tests "$dir/first.jsonl" && return 0
    why "$dir/log" "exit 0, but no proof that its tests ran and passed"
    return 1
  fi
  [[ $rc -ne 75 && $rc -ne 124 ]] || return $rc
  failed_tests "$dir/first.jsonl" > "$dir/failed" 2>> "$dir/log" || return 1
  [[ -s "$dir/failed" ]] && targets_explained "$dir/log" "$dir/failed" || return 1
  suite_filters "$dir/first.jsonl" "$dir/failed" > "$dir/suites" 2>> "$dir/log" && worth_another_run "$dir" || return 1
  pattern=$(paste -sd '|' - < "$dir/suites")
  rc=0
  attempt "$dir/log" scripts/test.sh "$package" --filter "$pattern" --event-stream-output-path "$dir/second.jsonl" || rc=$?
  [[ $rc -eq 0 ]] || return $rc
  if ! failed_tests "$dir/second.jsonl" > "$dir/failed-again" 2>> "$dir/log" || [[ -s "$dir/failed-again" ]] \
    || ! ran_all "$dir/second.jsonl" "$dir/failed"; then
    why "$dir/log" "the second run doesn't show every failed test passing"
    return 1
  fi
  attempt "$dir/log" scripts/test.sh "$package" --build || return $?
  cp "$dir/failed" "$dir/flake"
}

app_lane() { # <dir> <--mac|--ios>
  local dir=$1 lane=$2 rc=0 scope=() test
  attempt "$dir/log" scripts/test.sh "$lane" -resultBundlePath "$dir/first.xcresult" || rc=$?
  if [[ $rc -eq 0 ]]; then
    bundle_passed "$dir/first.xcresult" || { why "$dir/log" "exit 0, but no proof that its tests ran and passed"; return 1; }
  else
    [[ $rc -ne 75 && $rc -ne 124 ]] || return $rc
    [[ -e "$dir/first.xcresult" ]] && bundle_failed_tests "$dir/first.xcresult" > "$dir/failed" 2>> "$dir/log" || return 1
    # `<target>/<suite…>`; a test outside a suite as it is.
    awk -F/ '{ n = NF > 2 ? NF - 1 : NF; line = $1; for (i = 2; i <= n; i++) line = line "/" $i; print line }' "$dir/failed" \
      | sort -u > "$dir/suites"
    worth_another_run "$dir" || return 1
    while IFS= read -r test; do scope+=("-only-testing:$test"); done < "$dir/suites"
    rc=0
    attempt "$dir/log" scripts/test.sh "$lane" "${scope[@]}" -resultBundlePath "$dir/second.xcresult" || rc=$?
    [[ $rc -eq 0 ]] || return $rc
    if ! bundle_passed "$dir/second.xcresult" || ! bundle_ran_all "$dir/second.xcresult" "$dir/failed"; then
      why "$dir/log" "the second run doesn't show every failed test passing"
      return 1
    fi
    cp "$dir/failed" "$dir/flake"
  fi
  no_warnings "$dir"
}
worth_another_run() { # <dir>: 1-10 failed suites; more is no flake
  local count
  count=$(grep -c . "$1/suites")
  [[ $count -ge 1 && $count -le 10 ]] && return 0
  why "$1/log" "$count failed suites: not run again"
  return 1
}
no_warnings() { # <dir>
  local warnings
  warnings=$(own_warnings "$1/log")
  [[ -n "$warnings" ]] || return 0
  why "$1/log" "warnings (this repo allows none):"
  head -20 <<< "$warnings" >> "$1/log"
  return 1
}

run_lane() { # <lane> <dir>
  local lane=$1 dir=$2
  case "$lane" in
    build:--mac) attempt "$dir/log" scripts/build.sh && no_warnings "$dir" ;;
    build:--ios) attempt "$dir/log" scripts/build.sh --ios && no_warnings "$dir" ;;
    build:*) attempt "$dir/log" scripts/test.sh "${lane#build:}" --build ;;
    --mac|--ios) app_lane "$dir" "$lane" ;;
    guards) package_lane "$dir" PercolatorProtocol --guards ;;
    --host) whole_lane "$dir" scripts/test.sh --host ;;
    --website) own_status attempt "$dir/log" scripts/website.sh build ;;
    scripts/tests/*.sh) own_status whole_lane "$dir" "$lane" ;;
    *)
      if [[ $'\n'"$packages"$'\n' == *$'\n'"$lane"$'\n'* ]]; then package_lane "$dir" "$lane"; else
        why "$dir/log" "no command for this lane"
        return 1
      fi ;;
  esac
}

# What to read of a failed lane: its failures, then its last lines.
digest() ( # <log>; byte by byte: one invalid character must not end it
  export LC_ALL=C
  { grep -aE -A3 'recorded an issue|error: |^FAIL |: warning: |does not build|hang report' "$1" | awk '!seen[$0]++' | tail -40
    echo "..."
    tail -12 "$1"
  } | cut -c1-300 | tail -c 5000
)

# MARK: Run

limit=${PERCOLATOR_VERIFY_JOBS:-2}
[[ "$limit" =~ ^[1-9]$ ]] || die "PERCOLATOR_VERIFY_JOBS is 1 to 9"
status=() pids=() started=()   # by lane; no status = not run
count=${#plan[@]}
next=0 running=0 stop=0
[[ $count -gt 0 ]] || say "nothing to check"
while :; do
  while [[ $stop -eq 0 && $running -lt $limit && $next -lt $count ]]; do
    lane=${plan[next]}
    if has_passed "$lane"; then
      say "$lane passed before on this tree"
      status[next]=0
    else
      rm -f "$results/$(slug "$lane")" "$results/$(slug "$lane").log"
      mkdir -p "$work/$next"
      say "$lane"
      # A lane that dies without a status failed.
      ( trap - EXIT INT TERM; rc=0; run_lane "$lane" "$work/$next" < /dev/null || rc=$?; echo "$rc" > "$work/$next/rc.tmp"; mv "$work/$next/rc.tmp" "$work/$next/rc" ) &
      pids[next]=$! started[next]=$SECONDS
      running=$((running + 1))
    fi
    next=$((next + 1))
  done
  [[ $running -gt 0 ]] || break
  sleep "${PERCOLATOR_VERIFY_POLL:-1}"
  for ((i = 0; i < next; i++)); do
    [[ -n "${pids[i]:-}" ]] || continue
    ! kill -0 "${pids[i]}" 2> /dev/null || continue
    wait "${pids[i]}" 2> /dev/null
    pids[i]="" running=$((running - 1)) lane=${plan[i]} dir="$work/$i"
    rc=$(cat "$dir/rc" 2> /dev/null) && [[ "$rc" =~ ^[0-9]+$ ]] || rc=1
    status[i]=$rc
    took="$((SECONDS - started[i])) s"
    case "$rc" in
      0)
        note=passed
        if [[ -s "$dir/flake" ]]; then
          note=$(paste -sd ' ' - < "$dir/flake" | LC_ALL=C cut -c1-500)
          say "$lane passed ($took) on a second run, flaky: $note"
          printf '%s %s %s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${head:0:9}" "$lane" "$note" >> "$store/flakes.log"
          note="flaky: $note"
        else
          say "$lane passed ($took)"
        fi
        record "$lane" "$note" ;;
      75) say "$lane could not run ($took): the build queue gave up"; stop=1 ;;
      *)
        say "$lane failed (exit $rc, $took)"
        cp "$dir/log" "$results/$(slug "$lane").log" 2> /dev/null
        stop=1 ;;
    esac
    rm -rf "$dir"/*.xcresult "$dir"/*.jsonl
  done
done

# MARK: Verdict: a lane counts only with its own 0.

failed=0 unable=0 missing=0
for ((i = 0; i < count; i++)); do
  case "${status[i]:-}" in
    0) ;;
    75) unable=1 ;;
    "") missing=1 ;;
    *)
      failed=1
      echo
      say "${plan[i]} failed. Whole log: $results/$(slug "${plan[i]}").log"
      digest "$work/$i/log" ;;
  esac
done
[[ $failed -eq 0 ]] || exit 1
[[ $unable -eq 0 ]] || exit 75
[[ $missing -eq 0 ]] || { say "a lane did not run"; exit 1; }
unclean=$(changes)
if [[ -n "$unclean" || "$(git rev-parse HEAD)" != "$head" ]]; then
  say "the checks changed the checkout, so they tested something else than the commit:"
  head -20 <<< "$unclean"
  exit 1
fi
if [[ $in_queue -eq 0 && $everything -eq 0 ]]; then "$root/scripts/verified-tree.sh" record > /dev/null || die "recording the tree failed"; fi
say "${head:0:9} passed"
