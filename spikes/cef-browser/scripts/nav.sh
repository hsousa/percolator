#!/usr/bin/env bash
# Navigates the running host to an http/https URL (e.g. to sign in through
# the viewer). Usage: nav.sh <url>
set -euo pipefail
. "$(dirname "$0")/lib.sh"
url="${1:-}"
case "$url" in
  http://*|https://*) ;;
  *) echo "usage: nav.sh <http(s) url>" >&2; exit 2 ;;
esac
host_running || { echo "no host running (scripts/run.sh host, or run.sh viewer)" >&2; exit 3; }
nav_to "$url"
echo "navigated host to $url"
