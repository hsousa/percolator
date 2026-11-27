# Sourced by test.sh and test-vm.sh (#684): the UI/iOS lanes run `xcodebuild build-for-testing` (ticketed) then
# `test-without-building` (no xcode ticket). With -project/-scheme the test step gets every caller argument (build
# settings are accepted there); the build step only those that aren't test-only. The VM guest's -xctestrun run gets
# only the test-only ones.
#
# split_test_args <args...>: sets `test_args` = test-only options (selection, result bundle, iterations, retries,
# parallelism, time allowances, test configurations; a two-word option keeps its value) and `build_args` = the rest
# (build settings, -configuration, -derivedDataPath, -quiet, -testPlan, ...). A -resultBundlePath on both steps would
# fail the second (the bundle exists).

# Test-only options that take a value as the next argument.
test_only_valued=" -only-testing -skip-testing -resultBundlePath -resultBundleVersion -test-iterations
  -test-timeouts-enabled -default-test-execution-time-allowance -maximum-test-execution-time-allowance
  -parallel-testing-enabled -parallel-testing-worker-count -maximum-parallel-testing-workers
  -maximum-concurrent-test-device-destinations -maximum-concurrent-test-simulator-destinations
  -only-test-configuration -skip-test-configuration -testLanguage -testRegion
  -test-repetition-relaunch-enabled -collect-test-diagnostics "
# Test-only flags without a value.
test_only_flags=" -retry-tests-on-failure -run-tests-until-failure "

split_test_args() {
  build_args=()
  test_args=()
  while [[ $# -gt 0 ]]; do
    if [[ "$1" == -only-testing:* || "$1" == -skip-testing:* || "$test_only_flags" == *" $1 "* ]]; then
      test_args+=("$1")
    elif [[ "$test_only_valued" == *[[:space:]]"$1"[[:space:]]* ]]; then
      test_args+=("$1")
      if [[ $# -gt 1 ]]; then
        shift
        test_args+=("$1")
      fi
    else
      build_args+=("$1")
    fi
    shift
  done
}

# has_test_scope <args...>: 0 when the caller selected tests (-only-testing[:…]), so the lane's default scope is dropped
# (xcodebuild unions every -only-testing).
has_test_scope() {
  local argument
  for argument in "$@"; do
    [[ "$argument" == -only-testing:* || "$argument" == -only-testing ]] && return 0
  done
  return 1
}
