#include "tab_manager.h"

#include <array>
#include <string_view>

namespace pbh {

bool IsTabOp(const std::string& op) {
  static constexpr std::array<std::string_view, 14> kOps = {
      "tab.create", "tab.destroy", "nav", "back", "forward", "reload", "geometry", "input", "zoom", "screencast", "cdp",
      "viewer", "answer", "remoteinput"};
  for (std::string_view o : kOps) {
    if (op == o) return true;
  }
  return false;
}

}  // namespace pbh
