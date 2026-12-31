#include "section_click.h"

#include <cmath>

namespace pbh {

bool TakeInputName(ArgMap& args, std::string* by) {
  by->clear();
  auto it = args.find("by");
  if (it == args.end()) return true;
  const std::string name = it->second;
  args.erase(it);
  if (name.empty() || name.size() > 20) return false;
  for (char c : name) {
    if (c < '0' || c > '9') return false;
  }
  *by = name;
  return true;
}

void SectionClicks::Input(const SectionInput& input, const std::string& by, double now) {
  using K = SectionInput::Kind;
  if (input.kind == K::Hover) return;
  last_.reset();
  if (by.empty()) {
    agent_focus_ = true;
    return;
  }
  if (input.kind == K::MouseDown || input.kind == K::Tab) agent_focus_ = false;
  const bool key = input.kind == K::PressDown || input.kind == K::PressUp;
  if (key && agent_focus_) return;
  if (key || input.kind == K::LeftUp) last_ = Last{by, key, input.x, input.y, now};
}

void SectionClicks::AgentInput() {
  last_.reset();
  agent_focus_ = true;
}

std::optional<std::string> SectionClicks::Take(const SectionClick& click, double now) {
  std::optional<Last> last = std::move(last_);
  last_.reset();
  if (!last || last->key != click.key || !(now - last->at <= kSectionClickSeconds)) return std::nullopt;
  // Written so that NaN refuses.
  const bool near = std::fabs(click.x - last->x) <= kSectionClickDistance && std::fabs(click.y - last->y) <= kSectionClickDistance;
  if (!click.key && !near) return std::nullopt;
  return last->by;
}

bool IsAgentInput(std::string_view method) { return method.substr(0, 6) == "Input." || method.substr(0, 4) == "DOM."; }

}  // namespace pbh
