#!/usr/bin/env bash
# Build and run the browser host's unit tests. No CEF needed. ASan + UBSan, -Werror.
#   policy    src/policy.cc                                       tests/policy_tests.cc
#   protocol  src/protocol.cc                                     tests/protocol_tests.cc
#   units     args, page_rules, cdp_policy, event_limiter, output_budget (+ policy, log)   tests/units_tests.cc
#   socket    src/socket_server.mm (Foundation + dispatch, real sockets) tests/socket_server_tests.mm
# Usage: scripts/browser-host/test.sh   (CXX overrides the compiler, default clang++)
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." &> /dev/null && pwd)
host="$root/helpers/browser-host"
src="$host/src"
cxx=${CXX:-clang++}
out=$(mktemp -d "${TMPDIR:-/tmp}/browser-host-tests.XXXXXX")
trap 'rm -rf "$out"' EXIT
flags=(-std=c++20 -O1 -g -Wall -Wextra -Wpedantic -Wshadow -Wconversion -Wsign-conversion -Werror
  -fsanitize=address,undefined -fno-sanitize-recover=all)
status=0
build() { # name sources...
  local name=$1
  shift
  echo "== browser-host ${name}_tests"
  if ! "$cxx" "${flags[@]}" "$@" -o "$out/${name}_tests"; then
    status=1
    return 1
  fi
}
run() {
  "$out/${1}_tests" || status=1
}
build policy "$src/policy.cc" "$host/tests/policy_tests.cc" && run policy
build protocol "$src/protocol.cc" "$host/tests/protocol_tests.cc" && run protocol
build units "$src/args.cc" "$src/page_rules.cc" "$src/cdp_policy.cc" "$src/event_limiter.cc" "$src/output_budget.cc" \
  "$src/policy.cc" "$src/log.cc" "$host/tests/units_tests.cc" && run units
# Objective-C++ (ARC, blocks), Foundation only.
build socket -fobjc-arc -x objective-c++ "$src/socket_server.mm" "$host/tests/socket_server_tests.mm" -x none \
  "$src/protocol.cc" "$src/output_budget.cc" "$src/log.cc" -framework Foundation && run socket
exit $status
