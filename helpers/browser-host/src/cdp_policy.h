// What the owner may call over `cdp` (#322; full policy is #341), and the editing commands replayed input may run.
// Pure C++20; unit tested by tests/units_tests.cc. tab.mm parses the call (NSJSONSerialization) into a CdpCall.
#pragma once

#include <optional>
#include <string>
#include <vector>

#include "policy.h"

namespace pbh {

struct CdpCall {
  std::string method;
  bool has_session = false;   // a sessionId was given (never allowed: only the page's own target)
  bool has_url = false;       // params.url is a string (read for Page.navigate)
  std::string url;
  bool has_commands = false;  // params.commands present (Input.*)
  bool commands_ok = true;    // ... and an array of strings
  std::vector<std::string> commands;
};

struct CdpError {
  int code;  // DevTools error code: -32601 not allowed / reserved, -32602 bad params
  std::string message;
};

// nullopt = allowed. Order: host-reserved screencast methods; sessionId; allowlist (Runtime.evaluate,
// Runtime.callFunctionOn, Page.captureScreenshot|getLayoutMetrics|getNavigationHistory|navigate,
// Emulation.setEmulatedMedia|setDeviceMetricsOverride, DOM.* except DOM.setFileInputFiles, Input.*, Accessibility.*,
// Log.*, Console.*); Page.navigate: url string, http/https, ClassifyUrl(url, origin) allowed; Input.* `commands`
// (dispatchKeyEvent editing commands): each a string naming an allowed editing command (no clipboard: copy/cut/paste
// are not editing commands here).
std::optional<CdpError> CdpRefusal(const CdpCall& call, Origin origin);

// Cocoa's standard editing command names, without the trailing ':' (insert*, delete*, move*, select*, scroll*,
// page*, transpose*, case changes, marks, yank, complete, cancelOperation, noop, indent, writing direction).
// exact: case-sensitive Cocoa match (replayed doCommandBySelector:); else case-insensitive (Chromium editor command
// names, as in CDP Input.dispatchKeyEvent `commands`).
bool IsAllowedEditingCommand(const std::string& name, bool exact);

}  // namespace pbh
