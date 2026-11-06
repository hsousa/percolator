#include "page_rules.h"

#include <algorithm>
#include <cctype>
#include <cmath>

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

Origin OriginState::OnNavigationStart(bool redirect) {
  if (!redirect) {
    navigation_ = pending_ ? Origin::Person : current_;
    pending_ = false;
  }
  return navigation_;
}

bool GivesAgentControl(const std::string& op) { return op == "cdp"; }

}  // namespace pbh
