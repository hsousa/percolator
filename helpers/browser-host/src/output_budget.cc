#include "output_budget.h"

namespace pbh {

OutputBudget::Action OutputBudget::Admit(size_t queued, size_t bytes, bool event) {
  if (event) {
    if (shedding_ || queued + bytes > limits_.event_cap) {
      shedding_ = true;
      dropped_++;
      total_++;
      return Action::Shed;
    }
    return Action::Queue;
  }
  return queued + bytes > limits_.hard_cap ? Action::Overflow : Action::Queue;
}

uint64_t OutputBudget::Drained(size_t queued) {
  if (!shedding_ || queued > limits_.low_water) return 0;
  shedding_ = false;
  uint64_t n = dropped_;
  dropped_ = 0;
  return n;
}

}  // namespace pbh
