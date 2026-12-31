// `background{on}` (#1667): an awake tab nobody looks at. Its page view is hidden (`NSView.hidden`), so Chromium treats
// that one page as a background tab: no frames, no animation callbacks, `visibilityState` "hidden"; timers, network and
// sound go on (launch_switches.h). The daemon asks for it; what the host sees itself always wins: any use brings the
// page back before it runs, and a page in use is never hidden. Pure C++20, tested by tests/units_tests.cc.
#pragma once

#include <map>
#include <optional>
#include <string>

namespace pbh {

// An ask the daemon sent before it knew of a use (a viewer attached meanwhile) comes at most this long after it.
inline constexpr double kBackgroundAfterUseSeconds = 5;

// False only for the ops that work on a hidden page and don't mean somebody uses it. A new op brings the page back.
inline bool BringsPageBack(const std::string& op) {
  return op != "background" && op != "sleep.check" && op != "capture" && op != "section" && op != "appearance" && op != "tab.destroy";
}

// Exactly `on` = "true" | "false".
inline std::optional<bool> BackgroundArg(const std::map<std::string, std::string>& args) {
  auto on = args.find("on");
  if (args.size() != 1 || on == args.end() || (on->second != "true" && on->second != "false")) return std::nullopt;
  return on->second == "true";
}

struct PageUse {
  bool viewed = false;     // on this Mac
  bool casting = false;    // streamed to a remote viewer
  bool inspected = false;
  bool prompting = false;  // native UI of the page is open
  double idle = 0;         // seconds since the last op that brings the page back
};

inline bool MayHidePage(const PageUse& use) {
  return !use.viewed && !use.casting && !use.inspected && !use.prompting && use.idle >= kBackgroundAfterUseSeconds;
}

}  // namespace pbh
