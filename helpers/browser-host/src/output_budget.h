// Socket output budget (#322): what to do with a line when the owner is slow to read. Pure C++20; unit tested by
// tests/units_tests.cc, used by socket_server.mm.
// - Events are shed (dropped + counted) once unsent bytes + the line would pass `event_cap`; shedding then goes on
//   until the backlog drains to `low_water` (no half-delivered bursts), when Drained() hands back the count for one
//   `events.dropped{count,reason:"backlog"}` event.
// - Replies are never shed: queued up to `hard_cap`; past it the owner is hopeless and is dropped (Overflow).
#pragma once

#include <cstddef>
#include <cstdint>

namespace pbh {

struct OutputLimits {
  size_t event_cap = size_t{64} << 20;
  size_t hard_cap = size_t{256} << 20;
  size_t low_water = size_t{16} << 20;
};

class OutputBudget {
 public:
  enum class Action { Queue, Shed, Overflow };
  explicit OutputBudget(OutputLimits limits) : limits_(limits) {}
  // `queued` = unsent bytes now, `bytes` = the line incl. its newline.
  Action Admit(size_t queued, size_t bytes, bool event);
  // After writes: > 0 = count for one events.dropped (shedding stopped), once queued <= low_water.
  uint64_t Drained(size_t queued);
  bool shedding() const { return shedding_; }
  uint64_t total_dropped() const { return total_; }

 private:
  OutputLimits limits_;
  bool shedding_ = false;
  uint64_t dropped_ = 0, total_ = 0;
};

}  // namespace pbh
