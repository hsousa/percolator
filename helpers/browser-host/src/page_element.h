// Page notes (#1643, ADR 0069): what is under a point of a page, for the person. Pure C++20 (std only): argument
// parsing, the lookup script, cleaning and capping what it answered, and which hover lookup is answered. Unit tested by
// tests/page_element_tests.cc; tab.mm runs the script in an isolated world over the tab's own DevTools channel.
// Swift twin: PercolatorCore/Browser/BrowserPageElement.swift (caps, args, result keys).
#pragma once

#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "args.h"

namespace pbh {

// Caps of an answer, in UTF-8 bytes (cut at a code point) unless noted.
inline constexpr size_t kMaxElementUrl = 8192;        // a longer address is dropped, never cut into another one
inline constexpr size_t kMaxElementHops = 16;         // selectors in a path (one per shadow root or frame entered)
inline constexpr size_t kMaxElementSelector = 1500;    // one selector; a longer one empties the path
inline constexpr size_t kMaxElementTag = 64;
inline constexpr size_t kMaxElementRole = 64;
inline constexpr size_t kMaxElementLabel = 200;
inline constexpr size_t kMaxElementText = 400;
inline constexpr size_t kMaxElementHtml = 1200;
inline constexpr size_t kMaxElementStyles = 32;       // "name: value" lines
inline constexpr size_t kMaxElementStyle = 200;       // one line
// Seconds until a lookup / capture that got no answer (a hung page) fails.
inline constexpr double kElementTimeoutSeconds = 2;
inline constexpr double kCaptureTimeoutSeconds = 10;
// DevTools stops the script itself after this long (Runtime.evaluate `timeout`, ms), so it cannot hold up the page.
inline constexpr int kElementScriptMs = 500;
inline constexpr const char* kElementWorld = "percolator.notes";

struct ElementLookup {
  enum class Move { None, Parent, Child };
  bool has_point = false;
  double x = 0, y = 0;                // fractions of the view, 0...1
  bool hover = false;                 // superseded by a newer hover
  std::vector<std::string> selector;  // path, empty = by point
  Move move = Move::None;
};

// `element` args, exact key sets: {x,y[,hover:"true"]} | {selector[,move:"parent"|"child"]} | {selector,move:"child",x,y}
// (the child under that point). selector = JSON array of 1...kMaxElementHops non-empty selectors of at most
// kMaxElementSelector bytes. nullopt = invalidRequest.
std::optional<ElementLookup> ElementArgs(const ArgMap& args);

// The expression for Runtime.evaluate: the fixed script applied to the lookup (its strings as JSON literals). Answers
// one flat JSON object of strings. Reads the page and changes nothing. Never reads a form value, only whether it is empty.
std::string ElementScript(const ElementLookup& lookup);

// The script's answer cleaned for the wire, whatever the page did to it. Always: url (no user/password; "" when unknown),
// vw, vh (view, CSS px), sx, sy (scroll, CSS px), found "1"|"0". Found also: selector (JSON array; "[]" = cannot be found
// again), tag, role, label, text, html, x, y, w, h (fractions of the view, may lie outside 0...1), shown "1"|"0", frame
// "1"|"0" (another site's frame), field ""|"filled"|"empty"|"password", styles (JSON array of "name: value").
// A password field keeps no text, html or styles; any field no text. Line breaks and control characters become spaces.
// nullopt: not such an object.
std::optional<ArgMap> CleanElement(const std::string& json);

// `url` without user and password (any scheme with an authority).
std::string StripUserInfo(std::string_view url);

// Hover lookups of one tab: one runs, and only the newest is answered. Ids are the caller's, never reused.
class HoverLane {
 public:
  struct Step {
    std::optional<uint64_t> start;       // run this lookup now
    std::optional<uint64_t> superseded;  // answer this one `superseded` now
  };
  Step Offer(uint64_t id);
  // The running lookup ended. answer: it is still the newest (else it was answered `superseded` already).
  struct End {
    bool answer = false;
    std::optional<uint64_t> start;
  };
  End Done();

 private:
  std::optional<uint64_t> running_, waiting_;
  bool stale_ = false;  // running_ was superseded
};

}  // namespace pbh
