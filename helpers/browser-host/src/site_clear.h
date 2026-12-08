// `site.clear` (#321): the person's "clear site data" for one eTLD+1, run by the host itself. Pure C++20 (std only):
// argument validation, which origins / cookies belong to a site, the one-in-flight gate and the failure text.
// Unit tested by tests/units_tests.cc; tab.mm does the CEF work (SiteClearJob).
#pragma once

#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "args.h"

namespace pbh {

// Longest site (DNS name limit).
inline constexpr size_t kMaxSiteBytes = 253;
// Seconds one site.clear may take before it is answered `timed out` and its browser closed.
inline constexpr double kSiteClearTimeoutSeconds = 10;
// Seconds after the timeout before the job is released even when CEF never reports its browser closed (hard backstop).
inline constexpr double kSiteClearBackstopSeconds = 5;

// Canonical site as the daemon sends it: 1...253 bytes of [a-z0-9.-], no leading, trailing or doubled dot.
bool IsValidSite(std::string_view site);

// args must be exactly {site} and the value valid; else nullopt (invalidRequest).
std::optional<std::string> SiteArg(const ArgMap& args);

// Origins whose storage is cleared: http/https of the site and of www.<site> (no www. for an IPv4 address).
std::vector<std::string> SiteOrigins(std::string_view site);

// A cookie's domain attribute (leading dot allowed, any case) belongs to `site` (site itself or a subdomain).
bool CookieDomainInSite(std::string_view cookie_domain, std::string_view site);

// At most one site.clear in flight.
class SingleFlight {
 public:
  bool TryBegin() {
    if (busy_) return false;
    busy_ = true;
    return true;
  }
  void End() { busy_ = false; }
  bool busy() const { return busy_; }

 private:
  bool busy_ = false;
};

// Params JSON of Network.deleteCookies for one cookie. `partition_key_json` = the raw JSON value of the cookie's
// `partitionKey` as Network.getAllCookies returned it ("" = unpartitioned): carried over verbatim (an object in current
// Chromium, a string in older ones), else a partitioned (CHIPS) cookie is not deleted.
std::string DeleteCookieParams(std::string_view name, std::string_view domain, std::string_view path,
                               std::string_view partition_key_json);

// How a site.clear job ended (the first event that decides it wins).
enum class ClearOutcome { None, Success, Failed, TimedOut, Shutdown, Crashed, ClosedUnexpectedly };

// End-of-job state machine of one site.clear (#321), pure so the lifecycle is unit tested: it decides WHEN to close the
// browser, answer (once), end the one-in-flight gate and release the BrowserRegistry count; SiteClearJob (tab.mm) does
// the CEF work each returned action asks for. Events may arrive in any order and repeat; late ones are harmless.
//  - Result of DevTools (OnDevtoolsDone), OnTimeout, OnShutdown, OnCrash decide the outcome (first wins), then: browser
//    exists -> close it, answer + release only when it is closed (OnBrowserClosed); no browser yet -> answer + release at
//    once (CEF may never create it), a browser created later is closed and nothing else happens.
//  - OnBackstop (a fixed time after the timeout): answer + release even if the close never arrived.
//  - A close nobody asked for (OnBrowserClosed first) decides ClosedUnexpectedly and answers + releases.
class ClearLifecycle {
 public:
  struct Actions {
    bool run = false;              // start the DevTools work
    bool close_browser = false;    // ask CEF to close the browser
    bool answer = false;           // send the reply with outcome() (the job sends it once more at most: guarded here)
    bool release_gate = false;     // SingleFlight::End()
    bool release_registry = false; // BrowserRegistry::Removed() (once; the PageClient must not do it again)
    bool forget_job = false;       // the browser is closed: the job object may be freed
  };

  Actions OnBrowserCreated();
  Actions OnBrowserClosed();
  Actions OnDevtoolsDone(bool ok);
  Actions OnTimeout() { return Decide(ClearOutcome::TimedOut); }
  Actions OnShutdown() { return Decide(ClearOutcome::Shutdown); }
  Actions OnCrash() { return Decide(ClearOutcome::Crashed); }
  Actions OnBackstop();

  ClearOutcome outcome() const { return outcome_; }
  bool finished() const { return outcome_ != ClearOutcome::None; }
  bool released() const { return released_; }
  bool closed() const { return closed_; }
  bool browser_exists() const { return browser_ && !closed_; }

 private:
  Actions Decide(ClearOutcome o);
  Actions Release();

  ClearOutcome outcome_ = ClearOutcome::None;
  bool browser_ = false, closed_ = false, close_asked_ = false, released_ = false;
};

// "" when both parts worked, else "site.clear failed: cookies, storage" naming what failed.
std::string ClearFailureMessage(bool cookies_ok, bool storage_ok);

}  // namespace pbh
