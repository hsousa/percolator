// One navigation check for the raw `nav` / `tab.create` url and cdp `Page.navigate` (#341). Pure C++20; unit tested by
// tests/units_tests.cc.
#pragma once

#include <cstddef>
#include <string_view>

#include "policy.h"

namespace pbh {

// Longest URL the daemon (or an agent over cdp) may ask to navigate to; longer = BlockMalformed. Chromium's canonical
// URLs in OnBeforeBrowse keep the larger kMaxUrlLength.
inline constexpr size_t kMaxNavUrl = 8192;

enum class NavEntry { Nav, Cdp };

// Order: kMaxNavUrl cap (BlockMalformed), ClassifyUrl(url, origin, allowed); Cdp additionally requires http/https (so exact
// about:blank, which ClassifyUrl allows for Person, is BlockScheme there). Nav = ClassifyUrl as is.
Verdict CheckNavigation(std::string_view url, Origin origin, NavEntry entry, std::string_view allowed = {});

}  // namespace pbh
