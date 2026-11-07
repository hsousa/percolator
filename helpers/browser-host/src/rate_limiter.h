// Token bucket with a caller-supplied clock (#341), e.g. per tab for Runtime.evaluate / callFunctionOn. Pure C++20;
// unit tested by tests/units_tests.cc. Not thread-safe. (EventLimiter keys its buckets by fixed per-event rules and
// holds/coalesces events, so it is not reused here.)
#pragma once

namespace pbh {

class RateLimiter {
 public:
  // `burst` tokens at start and maximum, refilled at `per_second`.
  RateLimiter(double burst, double per_second) : burst_(burst), per_second_(per_second), tokens_(burst) {}
  // now = monotonic seconds. true = spend one token. A clock that goes backwards (or is not finite) never grants
  // tokens: it is refused (non-finite) or ignored (backwards; the later forward step is measured from the last
  // accepted time).
  bool Allow(double now_seconds);

 private:
  double burst_, per_second_, tokens_;
  double last_ = 0;
  bool started_ = false;
};

}  // namespace pbh
