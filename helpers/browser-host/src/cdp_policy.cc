#include "cdp_policy.h"

#include <array>
#include <cctype>
#include <string_view>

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

std::optional<CdpError> CdpRefusal(const CdpCall& call, Origin origin) {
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
  if (m == "Page.navigate") {
    if (!call.has_url) return BadParams("url required");
    if (!IsHttpScheme(call.url)) return BadParams("url scheme not allowed (http, https)");
    if (Verdict v = ClassifyUrl(call.url, origin); v != Verdict::Allow) {
      return BadParams(std::string("url blocked: ") + VerdictReason(v));
    }
  }
  if (StartsWith(m, "Input.") && call.has_commands) {
    if (!call.commands_ok) return BadParams("commands must be an array of strings");
    for (const std::string& c : call.commands) {
      if (!IsAllowedEditingCommand(c, false)) return BadParams("command not allowed: " + c.substr(0, 64));
    }
  }
  return std::nullopt;
}

}  // namespace pbh
