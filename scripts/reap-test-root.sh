#!/usr/bin/env bash
# Ends what one test run left behind (#462): SIGKILLs every process whose command line or working directory is under
# the run's temp root (`PERCOLATOR_TEST_ROOT`, from test.sh), and its process group (fixtures run in their own groups,
# so their children, e.g. a TERM-ignoring `sleep` loop, go too), then removes the root. test.sh runs it after every
# package run, however it ended (failures, xcslot's kill, a SIGKILLed test process).
#
# Usage: scripts/reap-test-root.sh <root>    root = /tmp/pt-XXXXXX (anything else is refused, exit 2)
set -uo pipefail
root=${1:-}
name=${root##*/}
[[ "$root" =~ ^(/private)?/tmp/pt-[A-Za-z0-9]{6}$ ]] || { echo "reap-test-root: refusing '$root'" >&2; exit 2; }
real="/private/tmp/$name"
self_group=$(ps -o pgid= -p $$ | tr -d ' ')

# pid and pgid of each process to end: argv mentions the root (either spelling) or its cwd is in it.
victims() {
  ps -axo pid=,pgid=,args= | awk -v a="/tmp/$name/" -v b="/tmp/$name " 'index($0, a) || index($0, b) { print $1, $2 }'
  lsof -a -d cwd -u "$(id -u)" -Fpn 2> /dev/null | awk -v r="$real" '
    /^p/ { pid = substr($0, 2) }
    /^n/ { path = substr($0, 2); if (path == r || index(path, r "/") == 1) print pid }' | while read -r pid; do
    echo "$pid $(ps -o pgid= -p "$pid" | tr -d ' ')"
  done
}

# Twice: a fixture may fork between the listing and the kill.
for _ in 1 2; do
  while read -r pid group; do
    # Our own group: this script, its awk/ps (their argv names the root) and the test.sh that runs it.
    [[ -z "$pid" || "$group" == "$self_group" ]] && continue
    if [[ -n "$group" && "$group" -gt 1 ]]; then kill -KILL -- "-$group" 2> /dev/null; fi
    kill -KILL "$pid" 2> /dev/null
  done < <(victims | sort -u)
done
# A killed test leaves what it made to test write failures: read-only directories, immutable (uchg) files.
chflags -R nouchg -- "$real" 2> /dev/null
chmod -R u+rwx -- "$real" 2> /dev/null
rm -rf -- "$real"
exit 0
