#!/usr/bin/env bash
# Build and run the browser host's unit tests. No CEF needed. ASan + UBSan, -Werror.
#   policy    src/policy.cc                                       tests/policy_tests.cc
#   protocol  src/protocol.cc                                     tests/protocol_tests.cc
#   units     args, page_rules, cdp_policy, event_limiter, output_budget, nav_policy, rate_limiter, input_policy, launch_switches, activity_counter, stall_watch, shutdown_children, native_ui, remote_input, site_clear, favicon, swipe_nav, tab_manager (+ policy, protocol, log)   tests/units_tests.cc
#   inspector devtools_router, ws_codec, inspector_secret, page_rules InspectorNavVerdict, tab op list (#415)   tests/inspector_tests.cc
#   page_element  src/page_element.cc (+ protocol, args, policy, page_rules, tab_manager, log)  tests/page_element_tests.cc
#   page_sleep  src/page_history.cc, src/page_sleep.cc (+ protocol, page_rules, policy)  tests/page_sleep_tests.cc
#   page_input  src/page_drag.cc, src/page_find.cc  tests/page_input_tests.cc
#   media     src/media_channel.cc (+ protocol, args, policy, log)  tests/media_tests.cc
#   socket    src/socket_server.mm (+ media_channel.cc, args.cc for SocketDirIsOurs; Foundation + dispatch, real sockets; fake PeerVerifier, never peer_verify.mm) tests/socket_server_tests.mm
#   inspector_bridge  src/inspector_bridge.mm (+ ws_codec, inspector_secret, log; Foundation + dispatch, real loopback TCP) tests/inspector_bridge_tests.mm
#   media_session  src/media_session.mm, src/screencast.mm, src/page_surface.mm, src/encoder.m (+ media_channel, args, policy, protocol, log; Foundation, VideoToolbox, real encoder, surfaces of its own, fake DevTools channel) tests/media_session_tests.mm
#   peer_verify  src/peer_verify.mm (+ log.cc; Foundation + Security, real AF_UNIX connection to itself) tests/peer_verify_tests.mm
#   section_click  src/section_click.cc  tests/section_click_tests.cc
#   section   helpers/issue-section/*.js on saved GitHub pages in a WebKit view (Swift)  helpers/issue-section/tests/section_tests.swift
#   extension  helpers/chromium-extension/*.js over the section's, with a stand-in `chrome` (Swift)  helpers/chromium-extension/tests/extension_tests.swift
#   safari_extension  the same with helpers/safari-extension's background.js  helpers/safari-extension/tests/extension_tests.swift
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
echo "== issue-section section_tests"
if swiftc -swift-version 6 -warnings-as-errors "$root/helpers/issue-section/tests/section_tests.swift" -o "$out/section_tests"; then
  "$out/section_tests" "$root/helpers/issue-section" || status=1
else
  status=1
fi
echo "== chromium-extension extension_tests"
if swiftc -swift-version 6 -warnings-as-errors "$root/helpers/chromium-extension/tests/extension_tests.swift" -o "$out/extension_tests"; then
  "$out/extension_tests" "$root/helpers" || status=1
else
  status=1
fi
echo "== safari-extension extension_tests"
if swiftc -swift-version 6 -warnings-as-errors "$root/helpers/safari-extension/tests/extension_tests.swift" -o "$out/safari_extension_tests"; then
  "$out/safari_extension_tests" "$root/helpers" || status=1
else
  status=1
fi
build policy "$src/policy.cc" "$host/tests/policy_tests.cc" && run policy
build protocol "$src/protocol.cc" "$host/tests/protocol_tests.cc" && run protocol
build units "$src/args.cc" "$src/page_rules.cc" "$src/cdp_policy.cc" "$src/event_limiter.cc" "$src/output_budget.cc" "$src/nav_policy.cc" "$src/rate_limiter.cc" "$src/input_policy.cc" "$src/launch_switches.cc" "$src/activity_counter.cc" "$src/stall_watch.cc" "$src/shutdown_children.cc" "$src/native_ui.cc" "$src/remote_input.cc" "$src/site_clear.cc" "$src/favicon.cc" "$src/swipe_nav.cc" "$src/protocol.cc" "$src/tab_manager.cc" \
  "$src/policy.cc" "$src/log.cc" "$host/tests/units_tests.cc" && run units
build section_click "$src/section_click.cc" "$host/tests/section_click_tests.cc" && run section_click
build inspector "$src/section_click.cc" "$src/devtools_router.cc" "$src/ws_codec.cc" "$src/inspector_secret.cc" "$src/page_rules.cc" \
  "$src/policy.cc" "$src/tab_manager.cc" "$host/tests/inspector_tests.cc" && run inspector
build page_element "$src/page_element.cc" "$src/protocol.cc" "$src/args.cc" "$src/policy.cc" "$src/page_rules.cc" \
  "$src/tab_manager.cc" "$src/log.cc" "$host/tests/page_element_tests.cc" && run page_element
build page_sleep "$src/page_history.cc" "$src/page_sleep.cc" "$src/protocol.cc" "$src/page_rules.cc" "$src/policy.cc" \
  "$host/tests/page_sleep_tests.cc" && run page_sleep
build page_input "$src/page_drag.cc" "$src/page_find.cc" "$host/tests/page_input_tests.cc" && run page_input
build media "$src/media_channel.cc" "$src/protocol.cc" "$src/args.cc" "$src/policy.cc" "$src/log.cc" "$host/tests/media_tests.cc" && run media
# Objective-C++ (ARC, blocks), Foundation only.
build socket -fobjc-arc -x objective-c++ "$src/socket_server.mm" "$host/tests/socket_server_tests.mm" -x none \
  "$src/protocol.cc" "$src/output_budget.cc" "$src/media_channel.cc" "$src/log.cc" "$src/args.cc" "$src/policy.cc" -framework Foundation && run socket
build inspector_bridge -fobjc-arc -x objective-c++ "$src/inspector_bridge.mm" "$host/tests/inspector_bridge_tests.mm" \
  -x none "$src/ws_codec.cc" "$src/inspector_secret.cc" "$src/log.cc" -framework Foundation && run inspector_bridge
# Real VideoToolbox encoder sessions + screencast fan-out over a fake DevTools channel; spins the main run loop.
# encoder.m is Objective-C (not ++): compiled alone, without -std=c++20.
# A compile failure here fails the run (status=1), never skips the suite silently.
encoder_o() {
  echo "== browser-host encoder.o"
  if ! "$cxx" -fobjc-arc -x objective-c -O1 -g -Wall -Wextra -Wpedantic -Wshadow -Werror -fsanitize=address,undefined \
    -fno-sanitize-recover=all -c "$src/encoder.m" -o "$out/encoder.o"; then
    status=1
    return 1
  fi
}
encoder_o && build media_session -fobjc-arc -x objective-c++ "$src/media_session.mm" "$src/screencast.mm" "$src/page_surface.mm" \
  "$host/tests/media_session_tests.mm" -x none "$out/encoder.o" "$src/media_channel.cc" "$src/protocol.cc" "$src/args.cc" "$src/policy.cc" \
  "$src/log.cc" -framework Foundation -framework VideoToolbox -framework CoreMedia -framework CoreVideo \
  -framework CoreGraphics -framework ImageIO -framework QuartzCore -framework IOSurface -framework AppKit && run media_session
# Real PeerVerifier (Security), separate so the socket suite never links it. The linker's ad-hoc signature gives the
# binary identifier peer_verify_tests (asserted by the suite).
build peer_verify -fobjc-arc -x objective-c++ "$src/peer_verify.mm" "$host/tests/peer_verify_tests.mm" -x none \
  "$src/log.cc" -framework Foundation -framework Security && run peer_verify
exit $status
