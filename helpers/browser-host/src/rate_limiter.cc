#include "rate_limiter.h"

#include <algorithm>
#include <cmath>

namespace pbh {

bool RateLimiter::Allow(double now) {
  if (!std::isfinite(now)) return false;
  if (!started_) {
    started_ = true;
    last_ = now;
  } else if (now > last_) {
    tokens_ = std::min(burst_, tokens_ + (now - last_) * per_second_);
    last_ = now;
  }
  if (tokens_ < 1.0 - 1e-9) return false;
  tokens_ = std::max(0.0, tokens_ - 1.0);
  return true;
}

}  // namespace pbh
