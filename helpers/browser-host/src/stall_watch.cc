#include "stall_watch.h"

namespace pbh {

StallWatch::Report StallWatch::Check(double now) {
  double last = last_.load(std::memory_order_relaxed);
  if (last < 0) return {};
  if (stalled_) {
    if (last != stall_beat_) {
      stalled_ = false;
      return {Report::Kind::Recovered, last - stall_beat_};
    }
    if (now >= next_still_) {
      next_still_ = now + repeat_;
      return {Report::Kind::Still, now - last};
    }
    return {};
  }
  if (now - last <= threshold_) return {};
  stalled_ = true;
  stall_beat_ = last;
  next_still_ = now + repeat_;
  return {Report::Kind::Stalled, now - last};
}

}  // namespace pbh
