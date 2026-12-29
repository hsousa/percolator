#include "page_find.h"

#include <utility>

#include "utf8.h"

namespace pbh {

namespace {
bool ValidUtf8(const std::string& s) {
  uint32_t cp = 0;
  for (size_t i = 0; i < s.size();) {
    if (!utf8::Next(s, i, cp)) return false;
  }
  return true;
}
}  // namespace

std::optional<FindArgs> ParseFind(const ArgMap& args) {
  auto text = args.find("text"), back = args.find("back");
  if (text == args.end() || args.size() != (back == args.end() ? 1u : 2u)) return std::nullopt;
  if (back != args.end() && back->second != "true") return std::nullopt;
  if (text->second.size() > kMaxFindText || !ValidUtf8(text->second)) return std::nullopt;
  return FindArgs{text->second, back == args.end()};
}

bool FindState::Start(const std::string& text) {
  const bool same = !text_.empty() && text == text_;
  shown_.active = 0;
  if (!same) shown_.count = 0;
  stepped_ = same;
  text_ = text;
  return same;
}

void FindState::Stop() {
  text_.clear();
  shown_ = {};
}

FindState::Then FindState::Report(int count, int active, bool final) {
  if (text_.empty()) return Then::Wait;
  if (count >= 0) shown_.count = count;
  if (active >= 0) shown_.active = active;
  if (shown_.count == 0) shown_.active = 0;
  if (!final) return Then::Wait;
  if (shown_.count == 0 || shown_.active > 0) return Then::Answer;
  return std::exchange(stepped_, true) ? Then::Wait : Then::Step;
}

}  // namespace pbh
