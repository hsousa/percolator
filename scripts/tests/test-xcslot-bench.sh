#!/usr/bin/env bash
# Tests for scripts/xcslot-bench.sh (#683) with fake jobs (--jobs-file): the outer hold on the machine-wide store, N
# concurrent copies per batch on the private store, prep/skip hooks, the summary, refusals.
# Run: scripts/tests/test-xcslot-bench.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
bench="$here/../xcslot-bench.sh"
xcslot="$here/../xcslot"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out"; fi
}

export XCSLOT_HOME=$work/real XCSLOT_BENCH_XCSLOT=$xcslot PROBE=$work/probe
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

"$xcslot" history --json > "$work/real.json" 2> "$work/out"
[[ $(jq 'length' "$work/real.json") -eq 1 && $(jq -r '.[0].label' "$work/real.json") == xcslot-bench \
  && $(jq '.[0].weight' "$work/real.json") -eq 64 ]]
check "the whole run held the machine-wide queue once, weight 64" $?

XCSLOT_HOME=$out/store "$xcslot" history --json > "$work/private.json" 2> "$work/out"
[[ $(jq -r '[.[].label | sub("/[0-9]+-[0-9]+/"; "/")] | sort | join(",")' "$work/private.json") == "fail/2/1,fail/2/2,fast/1/1,fast/2/1,fast/2/2" ]]
check "private history has one record per copy; skip_fail left out n=1" $?

[[ $(jq '[.[] | select(.label | startswith("fast/2/")) | .budget] | unique' -c "$work/private.json") == "[2]" ]]
check "a batch's budget is its n" $?

printf 'fast\t1\nfast\t2\nfail\t2\n' > "$work/expect"
cut -f1,2 "$out/batches.tsv" | diff - "$work/expect" > "$work/out"
check "batches.tsv: one row per batch" $?

grep -Eq '^fast +2 +2/2 +[0-9.]+ +[0-9.]+ +[0-9.]+ +[0-9]+ +[0-9.]+ +[0-9.]+ +-?[0-9]+$' "$out/summary.txt" \
  && grep -Eq '^fail +2 +0/2 ' "$out/summary.txt" && head -1 "$out/summary.txt" | grep -q '^job  *n  *ok  *wall_s'
check "summary: header, a row per batch, failures counted" $?

"$bench" --yes --n 1 --jobs fast --jobs-file "$work/jobs.sh" --out "$out" > "$work/out" 2>&1 \
  && [[ $(grep -c '^fast	1	' "$out/batches.tsv") -eq 2 && $(wc -l < "$out/batches.tsv") -eq 4 ]] \
  && [[ $(grep -Ec '^fast +1 +1/1 ' "$out/summary.txt") -eq 2 ]]
check "a rerun into the same --out appends its batch; each fast n=1 row counts only its own run" $?

"$bench" --summary "$out" > "$work/again" 2> "$work/out"
diff "$work/again" "$out/summary.txt" > "$work/out"
check "--summary reprints the same table" $?

mkdir -p "$work/empty"
printf 'fast\t3\t0\t1-1\n' > "$work/empty/batches.tsv"
"$bench" --summary "$work/empty" > "$work/out" 2>&1
grep -Eq '^fast +3 +0/3 +- ' "$work/out"
check "summary: a batch without records shows 0/n" $?

mkdir -p "$work/old/store/v1/history"
printf 'fast\t1\t0\n' > "$work/old/batches.tsv"
printf '{"pool":"xcode","seq":1,"label":"fast/1/1","enqueuedAt":"2026-11-15T10:00:00.000Z","admittedAt":"2026-11-15T10:00:00.000Z","endedAt":"2026-11-15T10:00:10.500Z","exit":0,"cores":18,"cpuSeconds":18}\n' \
  > "$work/old/store/v1/history/runs.jsonl"
"$bench" --summary "$work/old" > "$work/out" 2>&1
grep -Eq '^fast +1 +1/1 +10.5 +10.5 +342.9 +10 ' "$work/out"
check "summary: a batch row without an id (first format) still matches job/n/i; fractional dates" $?

"$bench" --summary "$work/none" > "$work/out" 2>&1
[[ $? -eq 2 ]]
check "--summary of a dir without batches.tsv exits 2" $?

if [[ $failures -gt 0 ]]; then
  echo "$failures failure(s)"
  exit 1
fi
echo "all passed"
