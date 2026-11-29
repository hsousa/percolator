#!/usr/bin/env bash
# Tests for scripts/xcslot-bench.sh (#683) with fake jobs (--jobs-file): the outer hold on the machine-wide store, N
# concurrent copies per batch on the private store, prep/skip hooks, the summary, refusals.
# Run: scripts/tests/test-xcslot-bench.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
bench="$here/../xcslot-bench.sh"
xcslot=$("$here/../checkout-xcslot.sh") || { echo "FAIL building xcslot"; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out"; fi
}

export XCSLOT_HOME=$work/real XCSLOT_BENCH_XCSLOT=$xcslot PROBE=$work/probe XCSLOT_BENCH_IDLE_PROBE=0.3 XCSLOT_BENCH_PROBE_WORK=1000
cat > "$work/jobs.sh" << 'JOBS'
job_fast() {
  xc "$1" perl -e 'my $t = times; 1 while times - $t < 0.2;
    open my $f, ">>", $ENV{PROBE}; print $f "run $ENV{XCSLOT_HOME} $ENV{XCSLOT_TICKET}\n"'
}
prep_fast() { local pids=(); wait_all ${pids[@]+"${pids[@]}"}; echo "prep $1" >> "$PROBE"; }
job_fail() { xc "$1" sh -c 'exit 3'; }
skip_fail() { [[ $1 -lt 2 ]]; }
prep_boom() { echo "boom $1" >> "$PROBE"; return 1; }
job_boom() { xc "$1" true; }
JOBS

"$bench" --jobs fast --jobs-file "$work/jobs.sh" < /dev/null > "$work/out" 2>&1
[[ $? -eq 2 ]] && grep -q 'pass --yes' "$work/out"
check "refuses without a terminal or --yes" $?

"$bench" --yes --jobs nope --jobs-file "$work/jobs.sh" > "$work/out" 2>&1
[[ $? -eq 2 ]] && grep -q "unknown job 'nope'" "$work/out" && [[ ! -d "$work/real" ]]
check "an unknown job is refused before anything is held" $?

"$bench" --yes --n 1,x --jobs fast --jobs-file "$work/jobs.sh" > "$work/out" 2>&1
[[ $? -eq 2 ]] && grep -q "got 'x'" "$work/out"
check "a bad --n is refused" $?

out=$work/run
"$bench" --yes --n 1,2 --jobs fast,boom,fail --jobs-file "$work/jobs.sh" --out "$out" > "$work/out" 2>&1
check "a run exits 0 (failed jobs are data)" $?

[[ $(grep -c '^boom ' "$PROBE") -eq 1 ]] && grep -q 'prep of boom n=1 failed, skipping boom' "$work/out"
check "a failed prep skips the rest of that job, the run goes on" $?

[[ $(grep -c '^prep ' "$PROBE") -eq 2 ]] && grep -qx 'prep 1' "$PROBE" && grep -qx 'prep 2' "$PROBE"
check "prep runs once per batch with its n" $?

[[ $(grep -c '^run ' "$PROBE") -eq 3 ]] && ! grep '^run ' "$PROBE" | grep -qv "^run $out/store xcode:"
check "1 + 2 copies ran, each on the private store with its own ticket" $?

[[ ! -e "$out/work" && -d "$out/store" && -f "$out/logs/fast-2-2.log" ]]
check "#798: the work folder is removed on exit; store and job logs stay" $?

"$xcslot" history --json > "$work/real.json" 2> "$work/out"
[[ $(jq 'length' "$work/real.json") -eq 1 && $(jq -r '.[0].label' "$work/real.json") == xcslot-bench \
  && $(jq '.[0].weight' "$work/real.json") -eq 64 ]]
check "the whole run held the machine-wide queue once, weight 64" $?

XCSLOT_HOME=$out/store "$xcslot" history --json > "$work/private.json" 2> "$work/out"
[[ $(jq -r '[.[].label | sub("/[0-9]+-[0-9]+-default/"; "/")] | sort | join(",")' "$work/private.json") == "fail/2/1,fail/2/2,fast/1/1,fast/2/1,fast/2/2" ]]
check "private history has one record per copy; skip_fail left out n=1" $?

[[ $(jq '[.[] | select(.label | startswith("fast/2/")) | .budget] | unique' -c "$work/private.json") == "[2]" ]]
check "a batch's budget is its n" $?

printf 'fast\t1\nfast\t2\nfail\t2\n' > "$work/expect"
cut -f1,2 "$out/batches.tsv" | diff - "$work/expect" > "$work/out"
check "batches.tsv: one row per batch" $?

grep -Eq '^fast +2 +default +2/2 +[0-9.]+ +[0-9.]+ +[0-9.]+ +[0-9]+ +[0-9.]+ +[0-9.]+ +-?[0-9]+ +[0-9.]+ +[0-9.]+$' "$out/summary.txt" \
  && grep -Eq '^fail +2 +default +0/2 ' "$out/summary.txt" && head -1 "$out/summary.txt" | grep -q '^job  *n  *qos  *ok  *wall_s.*probe_p99_ms$'
check "summary: header, a row per batch, failures counted" $?

"$bench" --yes --n 1 --jobs fast --jobs-file "$work/jobs.sh" --out "$out" > "$work/out" 2>&1 \
  && [[ $(grep -c '^fast	1	' "$out/batches.tsv") -eq 2 && $(wc -l < "$out/batches.tsv") -eq 4 ]] \
  && [[ $(grep -Ec '^fast +1 +default +1/1 ' "$out/summary.txt") -eq 2 ]]
check "a rerun into the same --out appends its batch; each fast n=1 row counts only its own run" $?

"$bench" --yes --keep-work --n 1 --jobs fast,boom --jobs-file "$work/jobs.sh" --out "$work/kept" > "$work/out" 2>&1 \
  && [[ -d "$work/kept/work" ]]
check "#798: --keep-work keeps the work folder" $?
pid=$(cat "$work/kept/work/.running" 2> /dev/null)
[[ "$pid" =~ ^[0-9]+$ ]] && ! kill -0 "$pid" 2> /dev/null
check "#807: work/ held the run's .running pid (the daemon's sweep spares it while it lives), dead once the run ended" $?
"$bench" --yes --n 1 --jobs boom --jobs-file "$work/jobs.sh" --out "$work/kept" > "$work/out" 2>&1 \
  && [[ ! -e "$work/kept/work" && $(wc -l < "$work/kept/batches.tsv") -eq 1 ]]
check "#798: a rerun without it removes a kept work folder (also when every job was skipped)" $?

# Stopped mid-batch (TERM, as xcslot relays it): the running copy is stopped before work/ goes, so nothing refills it.
cat >> "$work/jobs.sh" << 'JOBS'
job_slow() { xc "$1" sh -c 'echo $$ > "$PROBE.slow"; mkdir -p "$0"; while :; do touch "$0/$(date +%s)-$RANDOM"; sleep 0.1; done' "$out/work/refill"; }
JOBS
rm -f "$PROBE.slow"
"$bench" --yes --n 1 --jobs slow --jobs-file "$work/jobs.sh" --out "$work/stopped" > "$work/out" 2>&1 &
bench_pid=$!
for _ in $(seq 1 300); do [[ -s "$PROBE.slow" ]] && break; sleep 0.1; done
[[ -s "$PROBE.slow" ]]; check "#798: the slow job started (positive control)" $?
kill -TERM "$bench_pid"; wait "$bench_pid" 2> /dev/null
sleep 0.5
! kill -0 "$(cat "$PROBE.slow")" 2> /dev/null && [[ ! -e "$work/stopped/work" ]]
check "#798: a run stopped mid-batch stops its copies and still removes the work folder" $?

"$bench" --summary "$out" > "$work/again" 2> "$work/out"
diff "$work/again" "$out/summary.txt" > "$work/out"
check "--summary reprints the same table" $?

mkdir -p "$work/empty"
printf 'fast\t3\t0\t1-1\n' > "$work/empty/batches.tsv"
"$bench" --summary "$work/empty" > "$work/out" 2>&1
grep -Eq '^fast +3 +- +0/3 +- ' "$work/out"
check "summary: a batch without records shows 0/n" $?

mkdir -p "$work/old/store/v1/history"
printf 'fast\t1\t0\n' > "$work/old/batches.tsv"
printf '{"pool":"xcode","seq":1,"label":"fast/1/1","enqueuedAt":"2026-11-15T10:00:00.000Z","admittedAt":"2026-11-15T10:00:00.000Z","endedAt":"2026-11-15T10:00:10.500Z","exit":0,"cores":18,"cpuSeconds":18}\n' \
  > "$work/old/store/v1/history/runs.jsonl"
"$bench" --summary "$work/old" > "$work/out" 2>&1
grep -Eq '^fast +1 +- +1/1 +10.5 +10.5 +342.9 +10 .* +- +-$' "$work/out"
check "summary: a batch row without an id (first format) still matches job/n/i; fractional dates" $?

"$bench" --yes --qos utility,fast --jobs fast --jobs-file "$work/jobs.sh" > "$work/out" 2>&1
[[ $? -eq 2 ]] && grep -q "got 'fast'" "$work/out"
check "a bad --qos is refused" $?

"$bench" --yes --qos default,default --jobs fast --jobs-file "$work/jobs.sh" > "$work/out" 2>&1
[[ $? -eq 2 ]] && grep -q "lists 'default' twice" "$work/out"
check "a repeated --qos is refused (its batches would share an id)" $?

# A probe that writes nothing (here: exits at once) shows "-", never an earlier batch's numbers, and never aborts the
# run (its kill finds no process).
stale=$work/stale
mkdir -p "$stale/work"
printf '99.9\t99.9\n' > "$stale/work/probe"
XCSLOT_BENCH_PERL=false "$bench" --yes --n 1 --jobs fast --jobs-file "$work/jobs.sh" --out "$stale" > "$work/out" 2>&1
[[ $? -eq 0 ]] && [[ $(cut -f6,7 "$stale/batches.tsv") == $'-\t-' ]]
check "a probe that writes nothing shows '-' and the run goes on" $?

[[ $(jq -r '.[0].qos' "$work/real.json") == default ]] && grep -Eq '^probe at idle \(p50, p99 ms\): [0-9.]+	[0-9.]+$' "$out/machine.txt"
check "the hold itself runs at default QoS; machine.txt has the idle probe" $?

ab=$work/ab
: > "$PROBE"
# A ~20 ms burst: the probe's result lands well after its SIGTERM, so a read that doesn't wait for it shows "-".
XCSLOT_BENCH_PROBE_WORK=2000000 "$bench" --yes --n 1,2 --qos utility,default --jobs fast --jobs-file "$work/jobs.sh" --out "$ab" > "$work/out" 2>&1
check "an A/B run exits 0" $?

[[ $(awk -F'\t' '$6 !~ /^[0-9.]+$/ || $7 !~ /^[0-9.]+$/' "$ab/batches.tsv" | wc -l) -eq 0 ]] \
  && grep -Eq '^probe at idle \(p50, p99 ms\): [0-9.]+	[0-9.]+$' "$ab/machine.txt"
check "every batch and the idle line got the probe's result" $?

printf 'fast\t1\tutility\nfast\t1\tdefault\nfast\t2\tutility\nfast\t2\tdefault\n' > "$work/expect"
cut -f1,2,5 "$ab/batches.tsv" | diff - "$work/expect" > "$work/out" && [[ $(grep -c '^prep ' "$PROBE") -eq 4 ]]
check "--qos: one batch per n and QoS, prep redone before each" $?

XCSLOT_HOME=$ab/store "$xcslot" history --json > "$work/ab.json" 2> "$work/out"
[[ $(jq -r '[.[] | (.label | split("/")[2] | split("-")[2]) + "=" + .qos] | unique | join(",")' "$work/ab.json") == "default=default,utility=utility" ]] \
  && [[ $(grep -Ec '^fast +2 +default +2/2 ' "$ab/summary.txt") -eq 1 ]]
check "each batch's runs got its QoS; summary row per QoS" $?

"$bench" --summary "$work/none" > "$work/out" 2>&1
[[ $? -eq 2 ]]
check "--summary of a dir without batches.tsv exits 2" $?

if [[ $failures -gt 0 ]]; then
  echo "$failures failure(s)"
  exit 1
fi
echo "all passed"
