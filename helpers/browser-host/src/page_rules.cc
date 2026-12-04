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

namespace {

// The http(s) form of a request that uses the network (ws -> http, wss -> https), "" for every other scheme.
std::string NetworkUrl(const std::string& url) {
  std::string s = Scheme(url);
  if (s == "http" || s == "https") return url;
  if (s == "ws") return "http" + url.substr(2);
  if (s == "wss") return "https" + url.substr(3);
  return "";
}

}  // namespace

Verdict SubresourceVerdict(const std::string& url, Origin origin, std::string_view allowed) {
  std::string network = NetworkUrl(url);
  return network.empty() ? Verdict::Allow : ClassifyUrl(network, origin, allowed);
}

bool ForeignMainFrame(const std::string& url, const std::string& initiator, Origin origin) {
  if (origin != Origin::Agent || !IsHttpScheme(initiator)) return false;
  std::string key = PrivateHostKey(url);
  return !key.empty() && PrivateHostKey(initiator) != key;
}

std::string AllowedForInitiator(const std::string& initiator, const std::string& page_key, const std::string& next_key) {
  if (initiator.empty()) return page_key;
  std::string key = PrivateHostKey(initiator);
  if (key == page_key) return page_key;
  return key == next_key ? next_key : "";
}

Verdict RequestChain::Check(const std::string& url, Origin origin) {
  Verdict v = SubresourceVerdict(url, origin, allowed_);
  std::string network = NetworkUrl(url);
  if (!network.empty() && PrivateHostKey(network).empty()) allowed_.clear();
  return v;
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

void OriginState::Request(Origin o, const std::string& url) {
  reload_ = false;
  if (o == Origin::Agent) {
    AgentControl();
  } else {
    pending_ = true;
  }
  if (url.empty()) {
    requested_.reset();
  } else {
    requested_ = PrivateHostKey(url);
  }
}

void OriginState::AgentControl() {
  if (pending_) requested_.reset();  // a person's address is never the agent's to reach
  current_ = Origin::Agent;
  navigation_ = Origin::Agent;
  pending_ = false;
}

void OriginState::RequestReload(Origin o) {
  Request(o);
  reload_ = o == Origin::Agent;
}

Origin OriginState::OnNavigationStart(bool redirect, bool same_page, const std::string& url) {
  if (!redirect) {
    navigation_ = pending_ ? Origin::Person : current_;
    pending_ = false;
    // Only the requested address's own navigation takes its allowance: a page's may start first.
    if (requested_ && *requested_ == PrivateHostKey(url)) {
      chain_ = *requested_;
      requested_.reset();
    } else {
      chain_ = reload_ && same_page ? PrivateHostKey(url) : page_key_;
    }
    reload_ = false;
  }
  allowed_ = chain_;
  std::string key = PrivateHostKey(url);
  next_key_ = !key.empty() && (navigation_ == Origin::Person || key == allowed_) ? key : "";
  if (key.empty()) chain_.clear();  // later hops crossed a public address
  return navigation_;
}

void OriginState::OnCommit(const std::string& url) {
  current_ = navigation_;
  page_key_ = PrivateHostKey(url);
  next_key_.clear();
  if (requested_ && *requested_ != page_key_) requested_.reset();  // its navigation never started
}

bool GivesAgentControl(const std::string& op) { return op == "cdp"; }

LinkOpen LinkOpenFor(int disposition) {
  switch (disposition) {
    case kWodNewBackgroundTab: return LinkOpen::Background;
    case kWodNewForegroundTab:
    case kWodNewPopup:
    case kWodNewWindow: return LinkOpen::Foreground;
    default: return LinkOpen::Here;
  }
}

std::map<std::string, std::string> PopupEventData(const std::string& url, Origin from, std::string_view allowed, bool gesture,
                                                  bool background) {
  std::map<std::string, std::string> data{{"url", ClipEventUrl(url)},
                                          {"gesture", gesture ? "true" : "false"},
                                          {"origin", from == Origin::Agent ? "agent" : "person"}};
  if (Verdict v = ClassifyUrl(url, from, allowed); v != Verdict::Allow) data["blocked"] = VerdictReason(v);
  if (background) data["background"] = "true";
  return data;
}

}  // namespace pbh
