# Sourced (#798): which run results a worktree keeps, applied by the scripts that write them (perf.sh; test-vm.sh until #1011)
# after each run. The daemon applies the same rules with the default counts in every checkout it manages: the root
# .percolator.json disk.disposable mirrors them (#807; tests/test-gc.sh checks the counts match).
#   PERCOLATOR_VM_RESULTS_KEEP  newest .build/vm-results folders kept (the old test-vm.sh lane, gone in #1011; default 5)
#   PERCOLATOR_PERF_KEEP        newest perf.sh runs whose .xcresult/.trace stay in .build/perf (default 5)
#   PERCOLATOR_CAPTURE_KEEP     newest capture-marketing.sh run folders kept in .build/capture (#1185; default 3)
RETENTION_VM_RESULTS_DEFAULT=5
RETENTION_PERF_DEFAULT=5
RETENTION_CAPTURE_DEFAULT=3

# retention_keep <env name> <default>: prints the count; a value that is not an integer >= 1 fails with a message.
retention_keep() {
  local value=${!1:-$2}
  if [[ ! "$value" =~ ^[0-9]+$ ]] || ((10#$value < 1)); then
    echo "$1='$value' is not a count (an integer >= 1)" >&2
    return 2
  fi
  echo "$((10#$value))"
}

# stale_stamped <dir> <keep> [suffix...]: prints, one path per line, what is past retention among <dir>'s entries
# named <YYYYMMDD-HHMMSS>-…; anything else there is never listed. No suffix: every such entry but the newest <keep>.
# With suffixes: a run = the entries sharing a name once a suffix is cut off; lists the entries with those suffixes of
# every run but the newest <keep> (a run's files with other suffixes, perf.sh's .txt, stay and don't count as a run).
stale_stamped() {
  local dir=$1 keep=$2
  shift 2
  [[ -d "$dir" ]] || return 0
  local stamp='^[0-9]{8}-[0-9]{6}-' name suffix stem
  # Longest suffix first: ".trace.log" must not be read as a run named "….trace" with suffix ".log".
  local suffixes=()
  while IFS= read -r suffix; do suffixes+=("$suffix"); done \
    < <(for suffix in "$@"; do printf '%d\t%s\n' "${#suffix}" "$suffix"; done | sort -rn | cut -f2-)
  for name in "$dir"/*; do
    [[ -e "$name" || -L "$name" ]] || continue
    name=${name##*/}
    [[ "$name" =~ $stamp ]] || continue
    if [[ ${#suffixes[@]} -eq 0 ]]; then
      printf '%s\n' "$name"
      continue
    fi
    for suffix in "${suffixes[@]}"; do
      [[ "$name" == *"$suffix" ]] || continue
      printf '%s\n' "${name%"$suffix"}"
      break
    done
  done | sort -ru | tail -n +"$((keep + 1))" | while IFS= read -r stem; do
    if [[ ${#suffixes[@]} -eq 0 ]]; then
      printf '%s\n' "$dir/$stem"
      continue
    fi
    for suffix in "${suffixes[@]}"; do
      # `if`, not `&&`: a false last test would be the loop's status, and errexit + pipefail callers die on it.
      if [[ -e "$dir/$stem$suffix" || -L "$dir/$stem$suffix" ]]; then printf '%s\n' "$dir/$stem$suffix"; fi
    done
  done
  return 0
}

# What each writer's retention covers.
# A (former) test-vm.sh run in progress holds its pid in <folder>/.running: never stale while that pid lives (runs overlap in
# one worktree, and a long one is soon the oldest).
stale_vm_results() {
  local path pid
  stale_stamped "$1" "$2" | while IFS= read -r path; do
    pid=$(cat "$path/.running" 2> /dev/null) || pid=
    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2> /dev/null; then continue; fi
    printf '%s\n' "$path"
  done
  return 0
}
stale_perf_runs() { stale_stamped "$1" "$2" .xcresult .trace .trace.log; }
stale_capture_runs() { stale_stamped "$1" "$2"; }

# prune_stale: removes the paths on stdin (one per line).
prune_stale() {
  local path
  while IFS= read -r path; do
    [[ -n "$path" ]] && rm -rf -- "$path"
  done
  return 0
}
