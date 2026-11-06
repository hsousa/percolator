// Minimal assert harness for the pure C++ host libraries (no framework).
// CHECK(expr) counts a failure and keeps going; TestExit() prints a summary and returns the exit code.
#pragma once

#include <cstdio>

namespace pbh_test {
inline int checks = 0;
inline int failures = 0;

inline void Check(bool ok, const char* expr, const char* file, int line, const char* context) {
  ++checks;
  if (ok) return;
  ++failures;
  std::fprintf(stderr, "FAIL %s:%d: %s%s%s\n", file, line, expr, context[0] ? " | " : "", context);
}

inline int TestExit(const char* suite) {
  std::printf("%s: %d checks, %d failures\n", suite, checks, failures);
  return failures == 0 ? 0 : 1;
}
}  // namespace pbh_test

#define CHECK(expr) ::pbh_test::Check(static_cast<bool>(expr), #expr, __FILE__, __LINE__, "")
#define CHECK_CTX(expr, context) ::pbh_test::Check(static_cast<bool>(expr), #expr, __FILE__, __LINE__, (context))
