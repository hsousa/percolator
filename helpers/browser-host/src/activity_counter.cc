#include "activity_counter.h"

#include <utility>

namespace pbh {

ActivityCounter::ActivityCounter(std::function<void()> begin, std::function<void()> end)
    : begin_(std::move(begin)), end_(std::move(end)) {}

void ActivityCounter::Added() {
  if (live_++ == 0 && begin_) begin_();
}

bool ActivityCounter::Removed() {
  if (live_ <= 0) return false;
  if (--live_ > 0) return false;
  if (end_) end_();
  return true;
}

}  // namespace pbh
