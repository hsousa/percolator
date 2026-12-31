#include "cdp_policy.h"

#include <array>
#include <cctype>
#include <string_view>

#include "nav_policy.h"
#include "page_rules.h"

namespace pbh {

namespace {

constexpr std::string_view kEditingCommands[] = {
    "insertNewline", "insertNewlineIgnoringFieldEditor", "insertLineBreak", "insertParagraphSeparator", "insertTab",
    "insertTabIgnoringFieldEditor", "insertBacktab", "insertContainerBreak", "insertSingleQuoteIgnoringSubstitution",
    "insertDoubleQuoteIgnoringSubstitution", "deleteBackward", "deleteForward",
    "deleteBackwardByDecomposingPreviousCharacter", "deleteWordBackward", "deleteWordForward",
    "deleteToBeginningOfLine", "deleteToEndOfLine", "deleteToBeginningOfParagraph", "deleteToEndOfParagraph",
    "deleteToMark", "moveUp", "moveDown", "moveLeft", "moveRight", "moveForward", "moveBackward", "moveWordLeft",
    "moveWordRight", "moveWordForward", "moveWordBackward", "moveToBeginningOfLine", "moveToEndOfLine",
    "moveToLeftEndOfLine", "moveToRightEndOfLine", "moveToBeginningOfParagraph", "moveToEndOfParagraph",
    "moveToBeginningOfDocument", "moveToEndOfDocument", "moveParagraphForwardAndModifySelection",
    "moveParagraphBackwardAndModifySelection", "moveUpAndModifySelection", "moveDownAndModifySelection",
    "moveLeftAndModifySelection", "moveRightAndModifySelection", "moveForwardAndModifySelection",
    "moveBackwardAndModifySelection", "moveWordLeftAndModifySelection", "moveWordRightAndModifySelection",
    "moveWordForwardAndModifySelection", "moveWordBackwardAndModifySelection",
    "moveToBeginningOfLineAndModifySelection", "moveToEndOfLineAndModifySelection",
    "moveToLeftEndOfLineAndModifySelection", "moveToRightEndOfLineAndModifySelection",
    "moveToBeginningOfParagraphAndModifySelection", "moveToEndOfParagraphAndModifySelection",
    "moveToBeginningOfDocumentAndModifySelection", "moveToEndOfDocumentAndModifySelection", "pageUp", "pageDown",
    "pageUpAndModifySelection", "pageDownAndModifySelection", "scrollPageUp", "scrollPageDown", "scrollLineUp",
    "scrollLineDown", "scrollToBeginningOfDocument", "scrollToEndOfDocument", "centerSelectionInVisibleArea",
    "selectAll", "selectLine", "selectParagraph", "selectWord", "selectToMark", "setMark", "swapWithMark", "transpose",
    "transposeWords", "capitalizeWord", "uppercaseWord", "lowercaseWord", "changeCaseOfLetter", "yank", "complete",
    "cancelOperation", "noop", "indent", "makeBaseWritingDirectionNatural", "makeBaseWritingDirectionLeftToRight",
    "makeBaseWritingDirectionRightToLeft", "makeTextWritingDirectionNatural", "makeTextWritingDirectionLeftToRight",
    "makeTextWritingDirectionRightToLeft"};

bool EqualFold(std::string_view a, std::string_view b) {
  if (a.size() != b.size()) return false;
  for (size_t i = 0; i < a.size(); i++) {
    if (std::tolower(static_cast<unsigned char>(a[i])) != std::tolower(static_cast<unsigned char>(b[i]))) return false;
  }
  return true;
}

bool StartsWith(const std::string& s, std::string_view p) { return s.compare(0, p.size(), p) == 0; }

// One token of the audit line: bytes <= 0x20 and DEL become '_'.
std::string Field(std::string_view v) {
  std::string out(v);
  for (char& c : out) {
    if (static_cast<unsigned char>(c) <= 0x20 || c == 0x7f) c = '_';
  }
  return out;
}

CdpError NotAllowed(std::string message) { return {-32601, std::move(message)}; }
CdpError BadParams(std::string message) { return {-32602, std::move(message)}; }

}  // namespace

bool IsAllowedEditingCommand(const std::string& name, bool exact) {
  if (name.empty() || name.size() > 64) return false;
  for (std::string_view c : kEditingCommands) {
    if (exact ? c == name : EqualFold(c, name)) return true;
  }
  return false;
}

bool IsContextParam(std::string_view key) {
  return key == "contextId" || key == "uniqueContextId" || key == "executionContextId";
}

std::optional<CdpError> CdpRefusal(const CdpCall& call, Origin origin, std::string_view allowed) {
  const std::string& m = call.method;
  if (StartsWith(m, "Page.screencast") || m == "Page.startScreencast" || m == "Page.stopScreencast") {
    return NotAllowed("reserved by the host");
  }
  if (call.has_session) return NotAllowed("sessionId not allowed");
  static constexpr std::array<std::string_view, 8> exact = {
      "Runtime.evaluate",       "Runtime.callFunctionOn",     "Page.captureScreenshot",
      "Page.getLayoutMetrics",  "Page.getNavigationHistory",  "Page.navigate",
      "Emulation.setEmulatedMedia", "Emulation.setDeviceMetricsOverride"};
  static constexpr std::array<std::string_view, 5> prefixes = {"DOM.", "Input.", "Accessibility.", "Log.",
                                                               "Console."};
  bool ok = false;
  for (std::string_view e : exact) ok = ok || m == e;
  for (std::string_view p : prefixes) ok = ok || StartsWith(m, p);
  if (!ok || m == "DOM.setFileInputFiles") return NotAllowed("method not allowed");
  if (call.names_context) return BadParams("choosing a JavaScript context isn't allowed");
  if (m == "Page.navigate") {
    if (!call.has_url) return BadParams("url required");
    if (!IsHttpScheme(call.url)) return BadParams("url scheme not allowed (http, https)");
    if (Verdict v = CheckNavigation(call.url, origin, NavEntry::Cdp, allowed); v != Verdict::Allow) {
      return BadParams(std::string("url blocked: ") + VerdictReason(v));
    }
  }
  if (m == "Input.dispatchDragEvent") {
    if (!call.has_data || !call.data_is_object) return NotAllowed("drag data must be an object");
    if (call.files_state == CdpCall::FilesState::NonEmpty || call.files_state == CdpCall::FilesState::WrongType) {
      return NotAllowed("dragging files not allowed");
    }
  }
  if ((m == "Runtime.evaluate" || m == "Runtime.callFunctionOn") && call.has_script &&
      call.script_len > kMaxCdpScript) {
    return BadParams("script too large");
  }
  if (StartsWith(m, "Input.") && call.has_commands) {
    if (!call.commands_ok) return BadParams("commands must be an array of strings");
    for (const std::string& c : call.commands) {
      if (!IsAllowedEditingCommand(c, false)) return BadParams("command not allowed: " + c.substr(0, 64));
    }
  }
  return std::nullopt;
}

std::optional<std::string> UrlOrigin(std::string_view url) {
  size_t colon = url.find(':');
  if (colon == std::string_view::npos) return std::nullopt;
  std::string scheme(url.substr(0, colon));
  for (char& c : scheme) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
  if (scheme != "http" && scheme != "https") return std::nullopt;
  std::string_view rest = url.substr(colon + 1);
  if (rest.substr(0, 2) != "//") return std::nullopt;
  rest.remove_prefix(2);
  std::string_view authority = rest.substr(0, rest.find_first_of("/?#"));
  if (size_t at = authority.rfind('@'); at != std::string_view::npos) authority.remove_prefix(at + 1);
  std::string_view host = authority;
  std::string_view port;
  if (!authority.empty() && authority.front() == '[') {
    size_t close = authority.find(']');
    if (close == std::string_view::npos) return std::nullopt;
    host = authority.substr(0, close + 1);
    std::string_view after = authority.substr(close + 1);
    if (!after.empty() && after.front() != ':') return std::nullopt;
    if (!after.empty()) port = after.substr(1);
  } else if (size_t c = authority.rfind(':'); c != std::string_view::npos) {
    host = authority.substr(0, c);
    port = authority.substr(c + 1);
  }
  if (host.empty() || port.size() > 5) return std::nullopt;
  unsigned value = 0;
  for (char c : port) {
    if (c < '0' || c > '9') return std::nullopt;
    value = value * 10 + static_cast<unsigned>(c - '0');
  }
  if (value > 65535) return std::nullopt;
  if (port.empty()) value = scheme == "https" ? 443 : 80;
  std::string out = scheme + "://";
  for (char c : host) out += static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
  return out + ":" + std::to_string(value);
}

std::optional<CdpError> CdpSiteRefusal(std::string_view site, std::string_view committed) {
  auto blank = [](std::string_view u) { return u.empty() || u == "about:blank"; };
  // Every canonical local file page is one site (ADR 0022).
  if (IsLocalFileUrl(site) || IsLocalFileUrl(committed)) {
    if (IsLocalFileUrl(site) && IsLocalFileUrl(committed)) return std::nullopt;
    return CdpError{-32000, "page not on the authorized site"};
  }
  if (blank(site)) {
    if (blank(committed)) return std::nullopt;
  } else if (std::optional<std::string> want = UrlOrigin(site)) {
    if (want == UrlOrigin(committed)) return std::nullopt;
  }
  return CdpError{-32000, "page not on the authorized site"};
}

uint64_t Fnv1a(std::string_view bytes) {
  uint64_t h = 0xcbf29ce484222325ull;
  for (char c : bytes) {
    h ^= static_cast<uint8_t>(c);
    h *= 0x100000001b3ull;
  }
  return h;
}

std::string AuditLine(std::string_view tab, std::string_view method, std::string_view script,
                      const std::optional<CdpError>& refusal) {
  static constexpr char kHex[] = "0123456789abcdef";
  std::string hex(16, '0');
  uint64_t h = Fnv1a(script);
  for (int i = 15; i >= 0; i--, h >>= 4) hex[static_cast<size_t>(i)] = kHex[h & 0xf];
  std::string verdict = "ok";
  if (refusal) verdict = "refused:" + Field(refusal->message);
  return "cdp.audit tab=" + Field(tab) + " method=" + Field(method) + " len=" + std::to_string(script.size()) +
         " fnv1a=" + hex + " verdict=" + verdict;
}

bool IsAuditedCdpMethod(std::string_view method) {
  return method == "Runtime.evaluate" || method == "Runtime.callFunctionOn";
}

std::optional<CdpError> CdpGate(const CdpCall& call, Origin origin, RateLimiter& limiter, double now,
                                std::string_view allowed) {
  if (std::optional<CdpError> err = CdpRefusal(call, origin, allowed)) return err;
  if (IsAuditedCdpMethod(call.method) && !limiter.Allow(now)) return CdpError{-32000, "rate limited"};
  return std::nullopt;
}

bool IsDroppedDevToolsEvent(std::string_view method) { return method.substr(0, 8) == "Network."; }

}  // namespace pbh
