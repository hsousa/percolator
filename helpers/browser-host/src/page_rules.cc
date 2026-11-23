#include "page_rules.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <string_view>

namespace pbh {

double EvenPoints(double v, double scale) {
  double p = std::max(2.0, std::round(v));
  for (int i = 0; i < 2 && std::lround(p * scale) % 2 != 0; i++) p -= 1;
  return std::max(2.0, p);
}

std::string Clip(const std::string& s, size_t max) {
  if (s.size() <= max) return s;
  size_t n = max;
  while (n > 0 && (static_cast<unsigned char>(s[n]) & 0xC0) == 0x80) n--;
  return s.substr(0, n) + "\xE2\x80\xA6";
}

namespace {

std::string Scheme(const std::string& url) {
  size_t colon = url.find(':');
  if (colon == std::string::npos) return "";
  std::string scheme = url.substr(0, colon);
  for (char& c : scheme) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
  return scheme;
}

}  // namespace

bool IsHttpScheme(const std::string& url) {
  std::string s = Scheme(url);
  return s == "http" || s == "https";
}

Verdict SubresourceVerdict(const std::string& url, Origin origin) {
  std::string s = Scheme(url);
  if (s == "http" || s == "https") return ClassifyUrl(url, origin);
  if (s == "ws") return ClassifyUrl("http" + url.substr(2), origin);
  if (s == "wss") return ClassifyUrl("https" + url.substr(3), origin);
  return Verdict::Allow;
}

Verdict InspectorNavVerdict(const std::string& url) {
  static constexpr std::string_view kPrefix = "devtools://devtools/bundled/";
  std::string_view u(url);
  if (u.size() <= kPrefix.size() || u.substr(0, kPrefix.size()) != kPrefix) return Verdict::BlockScheme;
  for (char c : u) {
    unsigned char b = static_cast<unsigned char>(c);
    if (b <= 0x20 || b == 0x7f || c == '\\') return Verdict::BlockScheme;
  }
  return Verdict::Allow;
}

std::string UrlWithoutQuery(const std::string& url) { return url.substr(0, url.find_first_of("?#")); }

void OriginState::Request(Origin o) {
  if (o == Origin::Agent) {
    AgentControl();
  } else {
    pending_ = true;
  }
}

void OriginState::AgentControl() {
  current_ = Origin::Agent;
  navigation_ = Origin::Agent;
  pending_ = false;
}

void OriginState::RequestReload(Origin o) {
  Request(o);
  reload_ = o == Origin::Agent;
}

Origin OriginState::OnNavigationStart(bool redirect, bool same_page) {
  if (!redirect) {
    navigation_ = pending_ ? Origin::Person : current_;
    pending_ = false;
    bool reload = reload_ && same_page && navigation_ == Origin::Agent;
    reload_ = false;
    if (reload) return Origin::Person;
  }
  return navigation_;
}

bool GivesAgentControl(const std::string& op) { return op == "cdp"; }

}  // namespace pbh
