// A tab's Back/Forward across a sleep or a host restart (#1666, ADR 0070). CEF can read a browser's history but not put
// it back, so the entries before and after the live ones are kept here and a step past the live ends loads the saved
// address; Chromium's own list is then pruned to that page, so nothing is ever listed twice. Pure C++20, unit tested by
// tests/page_sleep_tests.cc; tab.mm feeds it Chromium's entries and does the loads.
#pragma once

#include <cstddef>
#include <optional>
#include <string>
#include <vector>

#include "args.h"

namespace pbh {

inline constexpr size_t kMaxHistoryEntries = 50;    // saved per tab, both ways together
inline constexpr size_t kMaxHistoryForward = 25;
inline constexpr size_t kMaxHistoryUrl = 8192;      // a longer address is left out, never cut
inline constexpr size_t kMaxHistoryTitle = 200;     // cut
inline constexpr size_t kMaxHistoryJson = 30000;    // one way, as JSON: two fit `tab.create` args; the far end goes first

struct HistoryItem {
  std::string url, title;
  bool post = false;  // a form's result: never saved (loading it again is not the same page)
  bool operator==(const HistoryItem&) const = default;
};

// Chromium's own entries, oldest first, and the shown one. Empty before the first page.
struct LiveHistory {
  std::vector<HistoryItem> items;
  size_t index = 0;
};

class PageHistory {
 public:
  // `tab.create` args `back`, `forward` (what BackJson/ForwardJson wrote; absent = none). false = malformed. `shown`: the
  // address being loaded, the shown page until Chromium has one (a step may come before it commits).
  bool Restore(const ArgMap& args, const std::string& shown);

  // Chromium's entries as they are now (every load state or address change). true: a saved step committed, prune
  // Chromium's list to the shown page, then call Pruned.
  bool Update(LiveHistory live);
  void Pruned(bool ok);

  struct Step {
    enum class Kind { None, Native, Load } kind = Kind::None;
    std::string url;  // Load
  };
  // Back (else Forward). Native = Chromium has the entry. Load = load `url`; the lists move when it commits. During a
  // step: from its target on. None while Busy: ask again after Pruned.
  Step Go(bool back);
  // A main-frame navigation started (not a redirect): any other than the step's ends the step.
  void Started(const std::string& url);
  // A new main-frame document committed (never an in-page address change); before the Update that lists it.
  void Committed();
  // A navigation to `url` was refused: ends the step when it is the step's.
  void Refused(const std::string& url);
  bool Busy() const { return state_ == State::Pruning; }
  // Another op replaced the step.
  void Cancel();

  bool CanBack() const;
  bool CanForward() const;
  // The shown page is a form's result.
  bool ShowsPost() const { return live_.index < live_.items.size() && live_.items[live_.index].post; }

  // Everything before / after the shown page, oldest first, as a flat JSON array: url, title, url, title...
  std::string BackJson() const;
  std::string ForwardJson() const;

 private:
  enum class State { Idle, Stepping, Pruning };
  std::vector<HistoryItem> Before() const;
  std::vector<HistoryItem> After() const;
  std::string Shown() const;

  State state_ = State::Idle;
  std::vector<HistoryItem> back_, forward_;  // before and after `live_`
  LiveHistory live_;
  std::string target_, target_title_;
  bool loading_first_ = false;  // `live_` is the address being loaded
  std::vector<std::string> replaced_;  // loads a step replaced before they reported their start
  bool started_ = false, committed_ = false;  // the step's load
  std::vector<HistoryItem> next_back_, next_forward_;
};

}  // namespace pbh
