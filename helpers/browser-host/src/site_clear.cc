#include "site_clear.h"

#include "protocol.h"

namespace pbh {

bool IsValidSite(std::string_view site) {
  if (site.empty() || site.size() > kMaxSiteBytes) return false;
  if (site.front() == '.' || site.back() == '.') return false;
  char prev = 0;
  for (char c : site) {
    bool ok = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '.';
    if (!ok) return false;
    if (c == '.' && prev == '.') return false;
    prev = c;
  }
  return true;
}

std::optional<std::string> SiteArg(const ArgMap& args) {
  if (args.size() != 1) return std::nullopt;
  auto it = args.find("site");
  if (it == args.end() || !IsValidSite(it->second)) return std::nullopt;
  return it->second;
}

std::vector<std::string> SiteOrigins(std::string_view site) {
  std::string s(site);
  std::vector<std::string> origins{"https://" + s, "http://" + s};
  // A host whose last label is a number is read as IPv4: `www.<it>` is not a URL and Chromium refuses it.
  std::string_view last = site.substr(site.rfind('.') + 1);
  if (last.find_first_not_of("0123456789") != std::string_view::npos) {
    origins.push_back("https://www." + s);
    origins.push_back("http://www." + s);
  }
  return origins;
}

bool CookieDomainInSite(std::string_view domain, std::string_view site) {
  if (!domain.empty() && domain.front() == '.') domain.remove_prefix(1);
  if (!domain.empty() && domain.front() == '.') return false;
  if (site.empty() || domain.size() < site.size()) return false;
  auto lower = [](char c) { return (c >= 'A' && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : c; };
  size_t off = domain.size() - site.size();
  for (size_t i = 0; i < site.size(); ++i) {
    if (lower(domain[off + i]) != site[i]) return false;
  }
  return off == 0 || domain[off - 1] == '.';
}

std::string DeleteCookieParams(std::string_view name, std::string_view domain, std::string_view path,
                               std::string_view partition_key_json) {
  std::string m = "{\"name\":" + JsonQuote(name) + ",\"domain\":" + JsonQuote(domain) + ",\"path\":" + JsonQuote(path);
  if (!partition_key_json.empty()) m += ",\"partitionKey\":" + std::string(partition_key_json);
  return m + "}";
}

ClearLifecycle::Actions ClearLifecycle::Release() {
  Actions a;
  if (released_) return a;
  released_ = true;
  a.answer = a.release_gate = a.release_registry = true;
  return a;
}

ClearLifecycle::Actions ClearLifecycle::Decide(ClearOutcome o) {
  Actions a;
  if (finished() || released_) return a;
  outcome_ = o;
  if (browser_ && !closed_) {
    if (!close_asked_) {
      close_asked_ = true;
      a.close_browser = true;
    }
    return a;  // answer + release at OnBrowserClosed (or the backstop)
  }
  return Release();  // no browser (yet): nothing to wait for
}

ClearLifecycle::Actions ClearLifecycle::OnBrowserCreated() {
  Actions a;
  if (browser_) return a;  // duplicate
  browser_ = true;
  if (finished() || released_) {  // too late: close it, nothing else is left to do
    close_asked_ = true;
    a.close_browser = true;
    return a;
  }
  a.run = true;
  return a;
}

ClearLifecycle::Actions ClearLifecycle::OnBrowserClosed() {
  Actions a;
  if (closed_) return a;
  closed_ = true;
  a.forget_job = true;
  if (released_) return a;
  if (!finished()) outcome_ = ClearOutcome::ClosedUnexpectedly;
  Actions r = Release();
  r.forget_job = true;
  return r;
}

ClearLifecycle::Actions ClearLifecycle::OnDevtoolsDone(bool ok) {
  return Decide(ok ? ClearOutcome::Success : ClearOutcome::Failed);
}

ClearLifecycle::Actions ClearLifecycle::OnBackstop() {
  if (released_) return {};
  if (!finished()) outcome_ = ClearOutcome::TimedOut;
  Actions a = Release();
  if (browser_ && !closed_) {
    a.close_browser = true;  // once more: harmless
    a.forget_job = false;    // the late OnBeforeClose still reaches the job
  }
  return a;
}

std::string ClearFailureMessage(bool cookies_ok, bool storage_ok) {
  if (cookies_ok && storage_ok) return "";
  std::string m = "site.clear failed: ";
  if (!cookies_ok) m += "cookies";
  if (!cookies_ok && !storage_ok) m += ", ";
  if (!storage_ok) m += "storage";
  return m;
}

}  // namespace pbh
