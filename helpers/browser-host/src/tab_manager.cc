#include "tab_manager.h"

#include <array>
#include <string_view>

namespace pbh {

bool IsTabOp(const std::string& op) {
  static constexpr std::array<std::string_view, 24> kOps = {
      "tab.create", "tab.destroy", "nav", "back", "forward", "reload", "geometry", "input", "zoom", "screencast", "cdp",
      "viewer", "answer", "remoteinput", "site.clear", "appearance", "inspector.open", "inspector.close",
      "element", "capture", "sleep.check", "find", "background", "section"};
  for (std::string_view o : kOps) {
    if (op == o) return true;
  }
  return false;
}

bool IsInspectorSurfaceOp(const std::string& op) {
  return op == "geometry" || op == "input" || op == "viewer" || op == "remoteinput";
}

}  // namespace pbh
