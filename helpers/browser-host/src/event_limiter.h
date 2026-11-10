// Per-tab, per-event-type rate limit for host -> daemon events (#322), so a page can't flood the socket. Pure C++20,
// clock passed in (seconds, monotonic); unit tested by tests/units_tests.cc. Not thread-safe (main.mm locks it).
//
// Token bucket per (tab, event): `burst` tokens, refilled at `per_sec`. Rules (RuleFor; other events unlimited,
// incl. tab-less ones like ready):
//   dialog, popup, menu, file, permission   burst 5, 1/s   dropped when empty (#344: a dropped request is answered by policy)
//   nav.blocked        burst 10,   2/s    dropped
//   cdp                burst 1000, 500/s  dropped (console/log spam; replies are never events)
//   text, cursor       burst 30,   30/s   coalesced
//   title, url, favicon burst 10,  5/s    coalesced
//   loading            burst 20,   10/s   coalesced
// Coalesced: when the bucket is empty the newest data is held (one per key, replacing older) and sent by TakeDue once
// a token is back, so the last state always arrives (later, possibly after other events). Dropped: counted per tab;
// TakeDue emits `events.dropped{count,reason:"rate"}` for that tab at most once a second.
#pragma once

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace pbh {

class EventLimiter {
 public:
  using Data = std::map<std::string, std::string>;
  struct Rule {
    double burst, per_sec;
    bool coalesce;
  };
  struct Out {
    std::string event, tab;
    Data data;
  };

  static std::optional<Rule> RuleFor(const std::string& event);
  // After Offer returned false: true = held (coalesced, will be sent), false = dropped (a native request so refused
  // must be answered by policy). EventSink::Emit's return value.
  static bool RefusedButHeld(const std::string& event);

  // true: send it now. false: held (coalesced) or dropped (counted).
  bool Offer(const std::string& event, const std::string& tab, const Data& data, double now);
  // Held events whose bucket has a token again, then per-tab drop reports; in order of (tab, event).
  std::vector<Out> TakeDue(double now);
  // Seconds from `now` until TakeDue may return something; < 0 when nothing is held or owed.
  double NextDue(double now) const;
  // The tab is gone: its buckets, held events and unreported drops are forgotten.
  void ForgetTab(const std::string& tab);
  uint64_t dropped_total() const { return dropped_total_; }

 private:
  struct Bucket {
    double tokens = 0, last = 0;
    bool started = false;
    bool held = false;
    Data data;
  };
  struct Drops {
    uint64_t count = 0;
    double last_report = -1e18;
  };
  static void Refill(Bucket& b, const Rule& r, double now);

  std::map<std::pair<std::string, std::string>, Bucket> buckets_;  // (tab, event)
  std::map<std::string, Drops> drops_;
  uint64_t dropped_total_ = 0;
};

}  // namespace pbh
