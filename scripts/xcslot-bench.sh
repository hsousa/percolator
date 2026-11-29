#!/usr/bin/env bash
# Concurrent build/test benchmark for the xcslot budget (#683): for each job and each N, N copies at once, each through
# `xcslot run` on a private store (budget N, so all are admitted and get their `XCSLOT_JOBS` share as in real use).
# Holds the whole machine-wide xcode queue meanwhile (weight 64): agents' runs wait (and may give up, exit 75).
#   scripts/xcslot-bench.sh [--yes] [--n 1,2,3,4] [--qos utility,default] [--jobs core-clean,…] [--snout DIR] [--out DIR]
#                           [--jobs-file F] [--keep-work]
#   scripts/xcslot-bench.sh --summary DIR     reprint the summary of a finished run
# Jobs: core-clean core-incr core-test core-test-scaled ui-test snout-clean snout-incr (default: all, this order).
#   *-clean: fresh scratch/DerivedData (dependencies copied from a seed); *-incr: touch one source, rebuild;
#   core-test/ui-test: scripts/test-package.sh (whole package, tests prebuilt unmeasured);
#   core-test-scaled: core-test with Swift Testing width 64/N (min 8), N >= 2 only (#682's open question).
# --qos (#686): each batch once per listed XCSLOT_QOS (default: default, as real runs). Every batch runs a latency
#   probe beside it (default QoS: a stand-in for the apps in use): p50/p99 ms per ~4 ms burst of work every 10 ms.
# Out: .build/bench/<stamp>/ (store/, logs/, batches.tsv, summary.txt; work/ = the copies' scratch and DerivedData, tens
#   of GB, removed on exit unless --keep-work, #798). Snout default ~/Code/personal/snout.
# Never run by an agent unasked: the person starts it (takes the whole machine 1-2 h).
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# This checkout's xcslot (the benchmark measures its code); XCSLOT_BENCH_XCSLOT: test hook.
xcslot=${XCSLOT_BENCH_XCSLOT:-}
[[ -n "$xcslot" ]] || [[ "${1:-}" == --summary ]] || xcslot=$("$root/scripts/checkout-xcslot.sh")

usage() { sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//' >&2; }

all_jobs=core-clean,core-incr,core-test,core-test-scaled,ui-test,snout-clean,snout-incr
confirmed=0 inner=0 summary_only="" keep_work=0
ns=1,2,3,4 qoses=default jobs=$all_jobs snout=$HOME/Code/personal/snout out="" jobs_file=""
args=("$@")
while [[ $# -gt 0 ]]; do
  case "$1" in
    --yes) confirmed=1 ;;
    --inner) inner=1 ;;
    --keep-work) keep_work=1 ;;
    --n) ns=${2:?--n needs a list}; shift ;;
    --qos) qoses=${2:?--qos needs a list}; shift ;;
    --jobs) jobs=${2:?--jobs needs a list}; shift ;;
    --snout) snout=${2:?--snout needs a dir}; shift ;;
    --out) out=${2:?--out needs a dir}; shift ;;
    --jobs-file) jobs_file=${2:?--jobs-file needs a file}; shift ;;
    --summary) summary_only=${2:?--summary needs a dir}; shift ;;
    -h | --help) usage; exit 0 ;;
    *) echo "xcslot-bench.sh: unknown argument '$1'" >&2; usage; exit 2 ;;
  esac
  shift
done

# MARK: Summary

# batches.tsv (job, n, swap-ins, batch id, qos, probe p50 ms, probe p99 ms; older rows end early: "-") +
# store/v1/history/runs.jsonl (labels job/n/<batch id>/i) -> one row per batch. The id keeps a rerun's batch apart from
# an earlier one of the same job and n (rows without one: job/n/i).
summarize() {
  local dir=$1
  [[ -f "$dir/batches.tsv" ]] || { echo "xcslot-bench.sh: no batches.tsv in $dir" >&2; return 2; }
  local history="$dir/store/v1/history/runs.jsonl"
  [[ -f "$history" ]] || history=/dev/null
  jq -rn --rawfile batches "$dir/batches.tsv" --slurpfile runs <(cat "$history") '
    def ts: capture("^(?<s>[^.Z]+)(\\.(?<f>[0-9]+))?Z$") as $m
      | ($m.s + "Z" | fromdateiso8601) + (if $m.f then ("0." + $m.f | tonumber) else 0 end);
    def r1: . * 10 | round / 10;
    def gib: . / 1073741824 | . * 100 | round / 100;
    ["job", "n", "qos", "ok", "wall_s", "mean_run_s", "jobs_per_h", "cpu_pct", "peak_gib", "peak_sum_gib", "swapins",
     "probe_p50_ms", "probe_p99_ms"],
    ($batches | split("\n")[] | select(length > 0) | split("\t") as [$job, $n, $swap, $batch, $qos0, $p500, $p990]
      | [($qos0 // "-"), ($p500 // "-"), ($p990 // "-")] as [$qos, $p50, $p99]
      | ($job + "/" + $n + "/" + (if $batch then $batch + "/" else "" end)) as $prefix
      | [$runs[] | select(.label | startswith($prefix))] as $rs
      | ($rs | length) as $count
      | if $count == 0 then [$job, $n, $qos, "0/" + $n, "-", "-", "-", "-", "-", "-", $swap, $p50, $p99] else
          ([$rs[] | (.admittedAt // .enqueuedAt) | ts] | min) as $start
          | ([$rs[] | .endedAt | ts] | max) as $end
          | (($end - $start) | if . <= 0 then 0.001 else . end) as $wall
          | ($rs[0].cores // 1) as $cores
          | [$job, $n, $qos, "\([$rs[] | select(.exit == 0)] | length)/\($n)", ($wall | r1),
             ([$rs[] | (.endedAt | ts) - ((.admittedAt // .enqueuedAt) | ts)] | add / length | r1),
             ($count / $wall * 3600 | r1),
             ([$rs[] | .cpuSeconds // 0] | add / ($wall * $cores) * 100 | round),
             ([$rs[] | .peakMemoryBytes // 0] | max | gib),
             ([$rs[] | .peakMemoryBytes // 0] | add | gib), $swap, $p50, $p99]
        end | map(tostring))
    | @tsv' | column -t -s $'\t'
}

if [[ -n "$summary_only" ]]; then
  summarize "$summary_only"
  exit $?
fi

# MARK: Validation (before holding anything)

IFS=, read -r -a job_list <<< "$jobs"
IFS=, read -r -a n_list <<< "$ns"
IFS=, read -r -a qos_list <<< "$qoses"
seen_qos=","
for qos in "${qos_list[@]}"; do
  [[ "$qos" == utility || "$qos" == default ]] || { echo "xcslot-bench.sh: --qos wants utility or default, got '$qos'" >&2; exit 2; }
  # A batch id is <time>-<pid>-<qos>: a repeat could share its id with the batch before it.
  [[ "$seen_qos" != *",$qos,"* ]] || { echo "xcslot-bench.sh: --qos lists '$qos' twice" >&2; exit 2; }
  seen_qos+="$qos,"
done
for n in "${n_list[@]}"; do
  [[ "$n" =~ ^[1-9][0-9]?$ ]] || { echo "xcslot-bench.sh: --n wants numbers 1-99, got '$n'" >&2; exit 2; }
done
if [[ -n "$jobs_file" ]]; then
  # shellcheck source=/dev/null
  source "$jobs_file"
fi

# MARK: Jobs (job_<name> label i: run one copy through `xc`; prep_<name> n: unmeasured setup)

core=$root/packages/PercolatorCore
ui=$root/packages/PercolatorUI
core_touch=$core/Sources/PercolatorCore/Sessions/SessionManager.swift

# The command through `xcslot run` on the private store (budget = this batch's n; memory gate off: N runs at once
# is the measurement, #685).
xc() {
  local label=$1
  shift
  XCSLOT_HOME=$store XCSLOT_BUDGET=$bench_n XCSLOT_MEMORY_GATE=0 XCSLOT_QOS=$bench_qos "$xcslot" run --label "$label" -- "$@"
}

# Waits for every pid (bash 3.2 + set -u: callers pass ${pids[@]+"${pids[@]}"}, an empty array is "unbound").
wait_all() {
  local pid
  for pid in "$@"; do wait "$pid" || true; done
}

# Unmeasured setup command: never queued.
setup() { XCSLOT_DISABLE=1 "$@"; }

# A SwiftPM seed (full build once) whose dependencies a fresh scratch copies (no network in the measured build).
seed() {
  local package=$1 name=$2
  [[ -d "$work/seed-$name" ]] && return 0
  echo "== seed $name" >&2
  setup swift build --quiet --package-path "$package" --scratch-path "$work/seed-$name" >&2
}

fresh_scratch() {
  local name=$1 scratch=$2 entry
  rm -rf "$scratch"
  mkdir -p "$scratch"
  for entry in checkouts repositories artifacts workspace-state.json; do
    [[ -e "$work/seed-$name/$entry" ]] && cp -cR "$work/seed-$name/$entry" "$scratch/"
  done
  return 0
}

# Each of the first n scratches built (tests too with --build-tests), concurrently, unmeasured.
ensure_built() {
  local package=$1 name=$2 n=$3 extra=${4:-} i pids=()
  seed "$package" "$name" || return 1
  for ((i = 1; i <= n; i++)); do
    [[ -d "$work/$name-$i" ]] || fresh_scratch "$name" "$work/$name-$i"
    setup swift build --quiet --package-path "$package" --scratch-path "$work/$name-$i" $extra >&2 &
    pids+=($!)
  done
  wait_all ${pids[@]+"${pids[@]}"}
}

prep_core_clean() {
  local i
  seed "$core" core || return 1
  for ((i = 1; i <= $1; i++)); do fresh_scratch core "$work/core-$i"; done
}
job_core_clean() { xc "$1" swift build --quiet --package-path "$core" --scratch-path "$work/core-$2"; }

prep_core_incr() {
  ensure_built "$core" core "$1"
  touch "$core_touch"
}
job_core_incr() { job_core_clean "$@"; }

prep_core_test() { ensure_built "$core" core "$1" --build-tests; }
job_core_test() { xc "$1" "$root/scripts/test-package.sh" "$core" --scratch-path "$work/core-$2"; }

prep_core_test_scaled() { prep_core_test "$@"; }
job_core_test_scaled() {
  local width=$((64 / bench_n))
  ((width < 8)) && width=8
  SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=$width job_core_test "$@"
}
skip_core_test_scaled() { [[ $1 -lt 2 ]]; }

prep_ui_test() { ensure_built "$ui" ui "$1" --build-tests; }
job_ui_test() { xc "$1" "$root/scripts/test-package.sh" "$ui" --scratch-path "$work/ui-$2"; }

snout_build() {
  local label=$1 i=$2
  (cd "$snout" && xc "$label" xcodebuild build -quiet -project Snout.xcodeproj -scheme Snout \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath "$work/snout-$i" \
    -clonedSourcePackagesDirPath "$work/snout-spm-$i" -skipPackagePluginValidation -skipMacroValidation \
    CODE_SIGNING_ALLOWED=NO)
}

snout_seed() {
  [[ -d "$snout/Snout.xcodeproj" ]] || { echo "xcslot-bench.sh: no Snout.xcodeproj in $snout (--snout)" >&2; return 1; }
  [[ -d "$work/snout-spm-seed" ]] && return 0
  echo "== seed snout" >&2
  (cd "$snout" && setup xcodebuild -resolvePackageDependencies -quiet -project Snout.xcodeproj -scheme Snout \
    -clonedSourcePackagesDirPath "$work/snout-spm-seed" >&2)
}

prep_snout_clean() {
  local i
  snout_seed || return 1
  for ((i = 1; i <= $1; i++)); do
    rm -rf "$work/snout-$i" "$work/snout-spm-$i"
    cp -cR "$work/snout-spm-seed" "$work/snout-spm-$i"
  done
}
job_snout_clean() { snout_build "$@"; }

prep_snout_incr() {
  local i pids=()
  snout_seed || return 1
  for ((i = 1; i <= $1; i++)); do
    [[ -d "$work/snout-spm-$i" ]] || cp -cR "$work/snout-spm-seed" "$work/snout-spm-$i"
    [[ -d "$work/snout-$i" ]] && continue
    bench_n=$1 snout_build "prep/$i" "$i" > /dev/null 2>&1 &
    pids+=($!)
  done
  wait_all ${pids[@]+"${pids[@]}"}
  local file
  file=$(cd "$snout" && git ls-files 'src/*.swift' | sort | head -1)
  [[ -z "$file" ]] || touch "$snout/$file"
}
job_snout_incr() { snout_build "$@"; }

for job in "${job_list[@]}"; do
  declare -F "job_${job//-/_}" > /dev/null || { echo "xcslot-bench.sh: unknown job '$job'" >&2; exit 2; }
done
"$xcslot" history --pool xcode > /dev/null 2>&1 || {
  echo "xcslot-bench.sh: $xcslot has no 'history' (#683): rebuild it (scripts/checkout-xcslot.sh)" >&2
  exit 2
}

# MARK: Outer: confirm, then hold the machine-wide queue for the whole run

if [[ $inner -eq 0 ]]; then
  if [[ $confirmed -eq 0 ]]; then
    if [[ ! -t 0 ]]; then
      echo "xcslot-bench.sh: takes the whole machine and the xcode queue for 1-2 h; start it from a terminal, or pass --yes" >&2
      exit 2
    fi
    read -r -p "xcslot-bench.sh holds the xcode queue and loads every core for 1-2 h. Start? [y/N] " answer
    [[ "$answer" == [yY]* ]] || exit 1
  fi
  [[ -n "$out" ]] || out=$root/.build/bench/$(date +%Y%m%d-%H%M%S)
  mkdir -p "$out"
  echo "== xcslot-bench: waiting for the whole xcode queue (weight 64); results in $out" >&2
  # Default QoS for the hold even with XCSLOT_QOS=utility exported: a clamp on the bench would clamp every batch.
  XCSLOT_QOS=default exec "$xcslot" run --weight 64 --label xcslot-bench --max-run 0 --max-idle 0 -- "$0" --inner --out "$out" ${args[@]+"${args[@]}"}
fi

# MARK: Inner: batches on the private store

[[ -n "$out" ]] || { echo "xcslot-bench.sh: --inner needs --out" >&2; exit 2; }
# Our own ticket's env would make every job a nested passthrough of the machine-wide ticket.
unset XCSLOT_TICKET XCSLOT_POOL XCSLOT_HELD XCSLOT_JOBS
store=$out/store
work=$out/work
mkdir -p "$store" "$work" "$out/logs"
# In use while this pid lives (#807): the daemon's disk.disposable sweep leaves a work/ holding a live .running alone,
# a second guard beside the outer hold's ticket (the sweep skips a checkout with a ticket).
echo "$$" > "$work/.running"
# However the run ends (also Ctrl-C/TERM). A batch still running would refill work/ behind the rm: its copies (and what
# they started: xcslot, the build) are stopped first. The job logs live outside work/.
pids=()
kill_tree() {
  local child
  for child in $(pgrep -P "$1" 2> /dev/null || true); do kill_tree "$child"; done
  kill -TERM "$1" 2> /dev/null || true
}
remove_work() {
  local pid
  [[ -z "${probe_pid:-}" ]] || kill "$probe_pid" 2> /dev/null || true
  for pid in ${pids[@]+"${pids[@]}"}; do kill_tree "$pid"; done
  wait_all ${pids[@]+"${pids[@]}"}
  rm -rf "$work" 2> /dev/null || { sleep 2; rm -rf "$work" || true; }
}
[[ $keep_work -eq 1 ]] || trap remove_work EXIT
# Appended: a rerun into the same --out (a job that failed or was skipped) adds its batches; work/ is still warm only
# when the earlier run had --keep-work.
touch "$out/batches.tsv"

swapins() { vm_stat | awk '/^Swapins:/ { gsub(/\./, "", $2); print $2 }'; }

# Latency probe (#686), default QoS: every 10 ms a fixed burst of work (~4 ms at idle on the bench Mac); on SIGTERM
# writes "p50<TAB>p99" ms of (burst + wake-up delay) to $1. A bare sleep/wake shows nothing: the scheduler boosts sleepers.
probe_start() {
  rm -f "$1"  # a probe that writes nothing must show "-", not an earlier batch's numbers
  "${XCSLOT_BENCH_PERL:-perl}" -MTime::HiRes=time,sleep -e '
    my ($out, $work) = @ARGV; my @d; my $stop = 0; $SIG{TERM} = sub { $stop = 1 };
    while (!$stop) { my $t = time; sleep 0.01; my $x = 0; $x += $_ for 1 .. $work; push @d, (time - $t - 0.01) * 1000 }
    my @s = sort { $a <=> $b } @d; @s = (0) unless @s;
    open my $f, ">", $out or die; printf $f "%.1f\t%.1f\n", $s[int(0.5 * $#s)], $s[int(0.99 * $#s)];
  ' "$1" "${XCSLOT_BENCH_PROBE_WORK:-400000}" &
  probe_pid=$!
}
# Sets probe (never call in $(…): a subshell can't wait for our child, and would read the file before perl writes it).
probe_stop() {
  kill -TERM "$probe_pid" 2> /dev/null || true
  wait "$probe_pid" 2> /dev/null || true
  probe=$(cat "$1" 2> /dev/null) || true
  [[ -n "$probe" ]] || probe=$'-\t-'
}

{
  echo "machine: $(sysctl -n machdep.cpu.brand_string), $(sysctl -n hw.perflevel0.physicalcpu) P + $(sysctl -n hw.perflevel1.physicalcpu 2> /dev/null || echo 0) E cores, $(($(sysctl -n hw.memsize) / 1073741824)) GB"
  echo "macOS $(sw_vers -productVersion), $(swift --version 2> /dev/null | head -1)"
  echo "commit $(git -C "$root" rev-parse --short HEAD)"
} > "$out/machine.txt"
probe_start "$work/probe-idle"
sleep "${XCSLOT_BENCH_IDLE_PROBE:-5}"
probe_stop "$work/probe-idle"
echo "probe at idle (p50, p99 ms): $probe" >> "$out/machine.txt"
cat "$out/machine.txt" >&2

for job in "${job_list[@]}"; do
  fn=${job//-/_}
  for n in "${n_list[@]}"; do
    if declare -F "skip_$fn" > /dev/null && "skip_$fn" "$n"; then continue; fi
    bench_n=$n
    if declare -F "prep_$fn" > /dev/null; then
      echo "== $job n=$n: prep" >&2
      "prep_$fn" "$n" || { echo "xcslot-bench.sh: prep of $job n=$n failed, skipping $job" >&2; continue 2; }
    fi
    for bench_qos in "${qos_list[@]}"; do
      # A prep is used up by its batch (incremental touch, clean scratch): redo it for each further QoS.
      if [[ "$bench_qos" != "${qos_list[0]}" ]] && declare -F "prep_$fn" > /dev/null; then
        "prep_$fn" "$n" || { echo "xcslot-bench.sh: prep of $job n=$n failed, skipping $job" >&2; continue 3; }
      fi
      echo "== $job n=$n qos=$bench_qos" >&2
      before=$(swapins)
      batch=$(date +%s)-$$-$bench_qos
      pids=()
      probe_start "$work/probe"
      for ((i = 1; i <= n; i++)); do
        "job_$fn" "$job/$n/$batch/$i" "$i" > "$out/logs/$job-$n-$i.log" 2>&1 &
        pids+=($!)
      done
      wait_all ${pids[@]+"${pids[@]}"}
      probe_stop "$work/probe"
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$job" "$n" "$(($(swapins) - before))" "$batch" "$bench_qos" "$probe" >> "$out/batches.tsv"
    done
  done
done

summarize "$out" | tee "$out/summary.txt"
