// Live-browser count that holds one App Nap-off activity while any browser lives. Pure: the host wraps
// NSProcessInfo begin/endActivity in the callbacks; tests count calls. Single-threaded (UI thread).
#pragma once

#include <functional>

namespace pbh {

class ActivityCounter {
 public:
  // begin runs on the 0 -> 1 transition, end on 1 -> 0.
  ActivityCounter(std::function<void()> begin, std::function<void()> end);
  void Added();
  // True only on the 1 -> 0 transition. At 0 it does nothing (no underflow) and returns false.
  bool Removed();
  int Live() const { return live_; }
  bool Held() const { return live_ >= 1; }

 private:
  std::function<void()> begin_;
  std::function<void()> end_;
  int live_ = 0;
};

}  // namespace pbh
