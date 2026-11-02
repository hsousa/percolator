#!/usr/bin/env bash
# Run `swift test` for every Percolator package (or one).
#
# Usage:
#   scripts/test.sh                              all packages
#   scripts/test.sh PercolatorCore                   one package
#   scripts/test.sh PercolatorCore --filter Config   extra args go to `swift test`
#   scripts/test.sh --mac                        Mac app unit tests (xcodebuild; extra args go to xcodebuild)
#   scripts/test.sh --ui                         Mac app UI tests: in the Tart VM (scripts/test-vm.sh) when this Mac has
#                                                one, else on this Mac's own screen. PERCOLATOR_UI=vm|local|auto overrides
#                                                (local is refused without PERCOLATOR_ALLOW_LOCAL=1: it takes over the screen)
#                                                (auto is the default; CI set, or running inside the VM, means local).
#
# Pipe through xcsift like the rest of the tooling:
#   scripts/test.sh 2>&1 | xcsift -f toon -E
set -euo pipefail
# swiftc colors diagnostics even when piped; xcsift can't parse colored warnings and reports 0.
export NO_COLOR=1
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &> /dev/null && pwd)
if [[ $# -gt 0 && ( "$1" == "--mac" || "$1" == "--ui" ) ]]; then
  mode="$1"; shift
  if [[ "$mode" == "--ui" && -z "${PERCOLATOR_UI_IN_VM:-}" ]]; then
    ui_lane=${PERCOLATOR_UI:-auto}
    if [[ "$ui_lane" == local && -z "${PERCOLATOR_ALLOW_LOCAL:-}" ]]; then
      echo "test.sh: PERCOLATOR_UI=local takes over this Mac's screen; only the person decides that. Set PERCOLATOR_ALLOW_LOCAL=1 as well to run it (see AGENTS.md, UI-test run policy)." >&2
      exit 2
    fi
    tart=${TART:-tart}
    image=${PERCOLATOR_VM_IMAGE:-percolator-golden}
    if [[ "$ui_lane" == vm ]]; then
      exec "$root/scripts/test-vm.sh" "$@"
    elif [[ "$ui_lane" == auto && -z "${CI:-}" ]] && command -v "$tart" > /dev/null \
      && "$tart" list 2> /dev/null | awk -v image="$image" '$1 == "local" && $2 == image { found = 1 } END { exit !found }'; then
      exec "$root/scripts/test-vm.sh" "$@"
    elif [[ "$ui_lane" != local ]]; then
      echo "test.sh: no VM lane here (no tart or no '$image' image, or CI): running the UI tests on this Mac; they take over the screen." >&2
    fi
  fi
  if [[ "$mode" == "--mac" ]]; then
    # The unit tests are hosted by the Debug app (PercolatorMacTests has TEST_HOST for Debug only), so a Release
    # test run would fail with an unrelated "bundle loader" error.
    previous=""
    for argument in "$@"; do
      if [[ "$argument" == "-configuration=Release" || ( "$previous" == "-configuration" && "$argument" == "Release" ) ]]; then
        echo "test.sh: --mac runs only in Debug (the unit tests are hosted by the Debug app); drop '-configuration Release'." >&2
        exit 2
      fi
      previous="$argument"
    done
  fi
  (cd "$root/apps/mac" && xcodegen generate --spec project.yml --quiet)
  only=PercolatorMacTests
  [[ "$mode" == "--ui" ]] && only=PercolatorMacUITests
  # xcodebuild unions every -only-testing, so the default target only applies when the caller scoped nothing.
  scope=("-only-testing:$only")
  for argument in "$@"; do
    [[ "$argument" == -only-testing:* || "$argument" == -only-testing ]] && scope=()
  done
  weight=1
  [[ "$mode" == "--ui" ]] && weight=2
  # In the VM guest nothing queues (the host run holds the slots): test-vm.sh sets XCSLOT_DISABLE=1.
  exec "$root/scripts/xcslot" run --weight "$weight" --label "test $mode" -- xcodebuild test \
    -project "$root/apps/mac/Percolator.xcodeproj" \
    -scheme Percolator \
    -destination 'platform=macOS' \
    -skipPackagePluginValidation \
    ${scope[@]+"${scope[@]}"} \
    "$@"
fi
packages=(PercolatorProtocol PercolatorSlots PercolatorCore PercolatorClient PercolatorUI)
if [[ $# -gt 0 && "$1" != -* ]]; then
  packages=("$1")
  shift
fi
status=0
for package in "${packages[@]}"; do
  dir="$root/packages/$package"
  [[ -d "$dir" ]] || continue
  echo "== $package"
  # One slot per package, so other jobs can interleave between packages.
  rc=0
  "$root/scripts/xcslot" run --weight 1 --label "test $package" -- swift test --package-path "$dir" "$@" || rc=$?
  if [[ $rc -eq 75 ]]; then
    echo "test.sh: queue full (xcslot exit 75), stopping" >&2
    exit 75
  elif [[ $rc -ne 0 ]]; then
    status=1
  fi
done
exit $status
