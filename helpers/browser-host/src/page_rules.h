// Small pure rules the tabs apply (#322): sizes, text clipping, scheme checks, subresource policy, tab origin.
// Pure C++20; unit tested by tests/units_tests.cc.
#pragma once

#include <cstddef>
#include <map>
#include <optional>
#include <string_view>
#include <utility>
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
Verdict SubresourceVerdict(const std::string& url, Origin origin, std::string_view allowed = {});

// The private host a request made by `initiator` (CEF request_initiator; empty = the browser itself) may reach on a tab
// whose page is on private host `page_key`: `page_key` for the page's own host, else "" (public, other private, "null").
// `next_key`: the private host of an allowed navigation not yet committed, whose document may request first.
std::string AllowedForInitiator(const std::string& initiator, const std::string& page_key,
                                const std::string& next_key = {});

// A main-frame request under Agent rules for a private host, started by a page that isn't on it (a public frame
// navigating the top page): blocked. Only an http(s) `initiator` is judged: the browser's own navigations come as "null".
bool ForeignMainFrame(const std::string& url, const std::string& initiator, Origin origin);

// One subresource request and its redirects (ADR 0024): a hop through a public address ends the private allowance.
class RequestChain {
 public:
  explicit RequestChain(std::string allowed) : allowed_(std::move(allowed)) {}
  Verdict Check(const std::string& url, Origin origin);

 private:
  std::string allowed_;
};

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
  // `url`: the address a `nav` / `tab.create` asked for (empty for history ops).
  void Request(Origin o, const std::string& url = {});
  // The private host the hop OnNavigationStart last classified may reach under Agent rules (ADR 0024).
  const std::string& allowed() const { return allowed_; }
  // The private host of the committed page, "" for a public one.
  const std::string& page_key() const { return page_key_; }
  const std::string& next_key() const { return next_key_; }
  void AgentControl();
  // Reload: Request(o), and an Agent reload also lets the next main-frame navigation to the shown URL (OnNavigationStart
  // `same_page`) reach its host: a load that failed before committing stays reloadable.
  void RequestReload(Origin o);
  // Main-frame OnBeforeBrowse: returns the origin to classify this navigation (or redirect) with.
  // allowed() then holds the private host `url` may be on: the requested address's, else the committed page's.
  Origin OnNavigationStart(bool redirect, bool same_page = false, const std::string& url = {});
  // Main-frame load committed (OnLoadStart).
  void OnCommit(const std::string& url = {});

 private:
  Origin current_;
  Origin navigation_;  // origin of the main-frame navigation in flight (or the last one)
  bool pending_ = false;
  bool reload_ = false;  // an Agent reload requested, not yet started
  std::optional<std::string> requested_;  // the private key of a requested address ("" = public), not yet started
  std::string chain_;                     // what the navigation in flight may still reach
  std::string allowed_;
  std::string page_key_;
  std::string next_key_;
};

// Where a link open the page or the person asked for goes (#1228). CEF cef_window_open_disposition_t values
// (static_assert in host_app.mm): new background tab (middle click, Cmd-click), new foreground tab (Shift-Cmd-click,
// Shift-click's new window, a popup), else Here (Chromium's own handling: the current tab).
enum class LinkOpen { Here, Foreground, Background };
inline constexpr int kWodNewForegroundTab = 3;
inline constexpr int kWodNewBackgroundTab = 4;
inline constexpr int kWodNewPopup = 5;
inline constexpr int kWodNewWindow = 6;
LinkOpen LinkOpenFor(int disposition);

// `popup` event data, every path that opens a new tab (window.open, target=_blank, middle/Cmd-click, the menu's Open
// Link): url (ClipEventUrl), gesture, origin (person|agent: the daemon opens an agent's under agent rules), blocked =
// VerdictReason when ClassifyUrl(url, from, allowed) refuses it, background "true" only for a background tab.
std::map<std::string, std::string> PopupEventData(const std::string& url, Origin from, std::string_view allowed, bool gesture,
                                                  bool background);

// Ops that put an agent in control of the tab (origin Agent at once): `cdp`.
bool GivesAgentControl(const std::string& op);

}  // namespace pbh
