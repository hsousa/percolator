// Percolator's section in an issue page (#1707, ADR 0073): which of the person's inputs a reported click came from. The
// script reports clicks, but input an agent sends over `cdp` looks just as real to a page, so only the host's own record
// of the last input counts. Pure C++20; unit tested by tests/section_click_tests.cc. tab.mm feeds it.
#pragma once

#include <optional>
#include <string>
#include <string_view>

#include "args.h"

namespace pbh {

inline constexpr const char* kSectionWorld = "percolator-section";
inline constexpr const char* kSectionBinding = "percolatorSectionClick";
inline constexpr double kSectionClickSeconds = 1;     // a click older than this is nobody's
inline constexpr double kSectionClickDistance = 0.01;  // of the view, either way
inline constexpr size_t kMaxSectionState = 4096;       // bytes of the `section` op's state
inline constexpr size_t kMaxSectionIssue = 512;

// The daemon's name for one input of a verified person (`by` of input and remoteinput): 1...20 digits. Takes it out of
// `args` (the parsers know no such key). Malformed = false; absent = true with `by` empty.
bool TakeInputName(ArgMap& args, std::string* by);

struct SectionInput {
  enum class Kind {
    Hover,       // a move without a button, a wheel: changes nothing here
    MouseDown,   // any button
    LeftUp,
    PressDown,   // Return, Enter or Space, which click the focused button
    PressUp,
    Tab,         // moves the focus
    Other
  };
  Kind kind = Kind::Other;
  double x = 0, y = 0;  // LeftUp: fractions of the view
};

// A click as the script reports it (`act` of helpers/issue-section/section.js).
struct SectionClick {
  bool key = false;
  double x = 0, y = 0;
};

class SectionClicks {
 public:
  // One input about to reach the page. `by` empty: not a verified person's, so it only takes away.
  void Input(const SectionInput& input, const std::string& by, double now);
  // An agent's `cdp` call that can act on the page (IsAgentInput).
  void AgentInput();
  // The name of the person's input this click came from, once; nullopt: refuse it.
  std::optional<std::string> Take(const SectionClick& click, double now);

 private:
  struct Last {
    std::string by;
    bool key;
    double x, y, at;
  };
  std::optional<Last> last_;
  // The agent may have moved the focus, so a key would press what the agent chose. Until the person moves it.
  bool agent_focus_ = false;
};

bool IsAgentInput(std::string_view method);

}  // namespace pbh
