// What the owner may call over `cdp`, and the editing commands replayed input may run.
// Pure C++20; unit tested by tests/units_tests.cc. tab.mm parses the call (NSJSONSerialization) into a CdpCall.
#pragma once

#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "policy.h"
#include "rate_limiter.h"

namespace pbh {

struct CdpCall {
  std::string method;
  bool has_session = false;   // a sessionId was given (never allowed: only the page's own target)
  bool has_url = false;       // params.url is a string (read for Page.navigate)
  std::string url;
  bool has_commands = false;  // params.commands present (Input.*)
  bool commands_ok = true;    // ... and an array of strings
  std::vector<std::string> commands;
  // Input.dispatchDragEvent: params.data must be an object whose `files` is absent or an empty array.
  enum class FilesState { Absent, EmptyArray, NonEmpty, WrongType };
  bool has_data = false;        // params.data present
  bool data_is_object = false;  // ... and an object
  FilesState files_state = FilesState::Absent;  // params.data.files
  // Runtime.evaluate `expression` / Runtime.callFunctionOn `functionDeclaration` (a string).
  bool has_script = false;
  size_t script_len = 0;  // UTF-8 bytes
  // params names a JavaScript world by id (IsContextParam, any value): ids are small numbers an agent can guess.
  bool names_context = false;
};

// contextId, uniqueContextId, executionContextId.
bool IsContextParam(std::string_view key);

// Longest expression / functionDeclaration (exactly this many is allowed).
inline constexpr size_t kMaxCdpScript = 65536;

struct CdpError {
  int code;  // DevTools error code: -32601 not allowed / reserved, -32602 bad params
  std::string message;
};

// nullopt = allowed. Order: host-reserved screencast methods; sessionId; allowlist (Runtime.evaluate,
// Runtime.callFunctionOn, Page.captureScreenshot|getLayoutMetrics|getNavigationHistory|navigate,
// Emulation.setEmulatedMedia|setDeviceMetricsOverride, DOM.* except DOM.setFileInputFiles, Input.*, Accessibility.*,
// Log.*, Console.*); Page.navigate: url string, http/https, ClassifyUrl(url, origin, allowed) allowed (`allowed` = the page's private host); Input.* `commands`
// (dispatchKeyEvent editing commands): each a string naming an allowed editing command (no clipboard: copy/cut/paste
// are not editing commands here).
// Also: any call naming a JavaScript context (-32602, #1707: Percolator's own scripts run in another world of the page);
// Input.dispatchDragEvent without an object `data`, or with `data.files` present and not an empty array
// (-32601); Runtime.evaluate / callFunctionOn script > kMaxCdpScript (-32602).
std::optional<CdpError> CdpRefusal(const CdpCall& call, Origin origin, std::string_view allowed = {});

// `scheme://host:port` of an http/https URL (scheme and host lowercased, userinfo dropped, default port 80/443 filled
// in, IPv6 literal kept in brackets); nullopt for any other scheme, no authority, an empty host or a bad port.
std::optional<std::string> UrlOrigin(std::string_view url);

// #537: the `cdp` op's `site` (the URL the daemon authorized) against the main frame's committed URL at dispatch.
// Blank site ("" / about:blank): only a blank committed page passes. Else both must have a UrlOrigin and they must be
// equal (a blank or unparsable committed page is refused). Refusal: -32000 "page not on the authorized site".
std::optional<CdpError> CdpSiteRefusal(std::string_view site, std::string_view committed);

// Runtime.evaluate / Runtime.callFunctionOn: audited (AuditLine) and rate limited per tab.
bool IsAuditedCdpMethod(std::string_view method);

// What the host applies to one cdp call: CdpRefusal first (a refused call spends no token), then, for an audited
// method, one token from the tab's `limiter` at monotonic `now` (none left: -32000 "rate limited", not queued).
std::optional<CdpError> CdpGate(const CdpCall& call, Origin origin, RateLimiter& limiter, double now,
                                std::string_view allowed = {});

// FNV-1a 64 (offset 0xcbf29ce484222325, prime 0x100000001b3).
uint64_t Fnv1a(std::string_view bytes);

// `cdp.audit tab=<id> method=<m> len=<bytes> fnv1a=<16 hex> verdict=<ok|refused:reason>` for one evaluate /
// callFunctionOn. Takes the script only to measure and hash it: the text never appears in the line. Spaces and control
// characters in tab/method/reason become '_' so the line has exactly these fields.
std::string AuditLine(std::string_view tab, std::string_view method, std::string_view script,
                      const std::optional<CdpError>& refusal);

// DevTools events the host never forwards to the owner (all Network.*, which Network.enable would start emitting).
bool IsDroppedDevToolsEvent(std::string_view method);

// Cocoa's standard editing command names, without the trailing ':' (insert*, delete*, move*, select*, scroll*,
// page*, transpose*, case changes, marks, yank, complete, cancelOperation, noop, indent, writing direction).
// exact: case-sensitive Cocoa match (replayed doCommandBySelector:); else case-insensitive (Chromium editor command
// names, as in CDP Input.dispatchKeyEvent `commands`).
bool IsAllowedEditingCommand(const std::string& name, bool exact);

}  // namespace pbh
