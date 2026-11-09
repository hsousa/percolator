// Main-thread stall watchdog (#317 review): the main (CEF UI) queue beats, a global-queue timer checks the beats and
// reports a stall once the last beat is older than the threshold, again every `repeat` seconds while it lasts, and its
// length when beats come back. Pure (std only): main.mm owns the timers and the log lines; units_tests.cc drives it
// with made-up times.
#pragma once

#include <atomic>

namespace pbh {

class StallWatch {
 public:
  struct Report {
    enum class Kind { None, Stalled, Still, Recovered };
    Kind kind = Kind::None;
    double seconds = 0;  // Stalled/Still: since the last beat; Recovered: last beat before the stall -> first after
  };
  StallWatch(double threshold, double repeat) : threshold_(threshold), repeat_(repeat) {}
  void Beat(double now) { last_.store(now, std::memory_order_relaxed); }  // main queue
  Report Check(double now);                                               // the checker's queue only
  bool stalled() const { return stalled_; }

 private:
  const double threshold_, repeat_;
  std::atomic<double> last_{-1};  // < 0: no beat yet (nothing to watch)
  bool stalled_ = false;
  double stall_beat_ = 0, next_still_ = 0;
};

}  // namespace pbh
