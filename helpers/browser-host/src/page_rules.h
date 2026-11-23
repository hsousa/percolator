// Small pure rules the tabs apply (#322): sizes, text clipping, scheme checks, subresource policy, tab origin.
// Pure C++20; unit tested by tests/units_tests.cc.
#pragma once

#include <cstddef>
#include <string>

#include "policy.h"

namespace pbh {

// Integral points whose device-pixel size is even (4:2:0 encode, spike: a 1463 px frame encoded at 1462): round,
// then -1 pt (at most twice) until round(pts * scale) is even; never below 2.
double EvenPoints(double v, double scale);

// At most `max` bytes, cut on a UTF-8 boundary, "…" appended when cut.
std::string Clip(const std::string& s, size_t max);

// Host-emitted event fields (page-controlled text): url-like fields (url, popup.url, download.cancelled.url,
// nav.blocked.url, dialog.url) at kMaxUrlLength, title at kMaxEventTitle; both via Clip (UTF-8 safe, "…" appended).
inline constexpr size_t kMaxEventTitle = 4096;
inline std::string ClipEventUrl(const std::string& s) { return Clip(s, kMaxUrlLength); }
inline std::string ClipEventTitle(const std::string& s) { return Clip(s, kMaxEventTitle); }

// Scheme (text before the first ':', case-insensitive) is http or https.
bool IsHttpScheme(const std::string& url);

// Subresource / WebSocket request (OnBeforeResourceLoad; never the main-frame document, that is OnBeforeBrowse):
// http/https/ws/wss (ws -> http, wss -> https) go through ClassifyUrl with the tab origin (link-local blocked for
// both origins, loopback/RFC 1918/CGNAT/local names for Agent); every other scheme (data:, blob:, about:,
// chrome-extension:, devtools: … the page's own or CEF internals, no network) is Allow.
Verdict SubresourceVerdict(const std::string& url, Origin origin);

// An inspector surface's navigation (#415; main frame, sub-frames, redirects): Allow only for Chromium's canonical
// `devtools://devtools/bundled/<path>` (exact lowercase prefix, non-empty path, no backslash, control or space byte);
// everything else BlockScheme. Tabs and agents never get this rule (ClassifyUrl refuses devtools: for both origins).
Verdict InspectorNavVerdict(const std::string& url);
// `url` up to its first '?' or '#' (an inspector surface's dialog url: the frontend's query holds the bridge secret).
std::string UrlWithoutQuery(const std::string& url);

// A tab's origin (who drives it), host side.
// - current(): what subresources, popups, sub-frames and page-initiated navigations are classified with.
// - Request(o) (nav / back / forward / reload): Agent applies at once (more restrictive, never waits); Person is
//   pending until the next main-frame navigation starts (OnNavigationStart, not a redirect), is used for that
//   navigation and its redirects, and becomes current() only when it commits (OnCommit). A load that is blocked or
//   fails before committing leaves current() as it was.
// - AgentControl() (any `cdp` op): Agent at once, for current, the pending request and an in-flight navigation.
// A pending Person request that produces no navigation (same-document history step) is applied to the next main-frame
// navigation the tab starts.
class OriginState {
 public:
  explicit OriginState(Origin initial) : current_(initial), navigation_(initial) {}
  Origin current() const { return current_; }
  bool pending() const { return pending_; }
  void Request(Origin o);
  void AgentControl();
  // Reload (#873): Request(o), and a reload by the Agent also lets the next main-frame navigation to the committed URL
  // classify as Person (OnNavigationStart `same_page`): a loopback page the person loaded stays reloadable.
  void RequestReload(Origin o);
  // Main-frame OnBeforeBrowse: returns the origin to classify this navigation (or redirect) with.
  // `same_page`: the URL is the page the tab shows. Only that navigation (not its redirects, not current()) gets Person.
  Origin OnNavigationStart(bool redirect, bool same_page = false);
  // Main-frame load committed (OnLoadStart).
  void OnCommit() { current_ = navigation_; }

 private:
  Origin current_;
  Origin navigation_;  // origin of the main-frame navigation in flight (or the last one)
  bool pending_ = false;
  bool reload_ = false;  // an Agent reload requested, not yet started
};

// Ops that put an agent in control of the tab (origin Agent at once): `cdp`.
bool GivesAgentControl(const std::string& op);

}  // namespace pbh
