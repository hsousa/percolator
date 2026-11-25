#include "nav_policy.h"

#include <string>

#include "page_rules.h"

namespace pbh {

Verdict CheckNavigation(std::string_view url, Origin origin, NavEntry entry, std::string_view allowed) {
  if (url.size() > kMaxNavUrl) return Verdict::BlockMalformed;
  std::string s(url);
  Verdict v = ClassifyUrl(s, origin, allowed);
  if (v == Verdict::Allow && entry == NavEntry::Cdp && !IsHttpScheme(s)) return Verdict::BlockScheme;
  return v;
}

}  // namespace pbh
