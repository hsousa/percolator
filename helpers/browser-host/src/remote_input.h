// remote_input.h (#317): a remote viewer's input, fractions of the page -> CDP Input.* params in CSS px. Pure C++ (std
// only), unit tested by tests/units_tests.cc TestRemoteInput. Mirrors Swift `BrowserRemoteInput.validated()` (the daemon
// clamps first; the host refuses instead of clamping). tab.mm only sends the result over the tab's DevTools channel.
#pragma once

#include <cstddef>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <vector>

#include "args.h"

namespace pbh {

inline constexpr size_t kMaxRemoteText = 16 << 10;     // text: UTF-8 bytes (= BrowserRemoteInput.maxTextBytes)
inline constexpr size_t kMaxRemoteCompose = 4 << 10;   // compose text: UTF-8 bytes (= maxComposeBytes)
inline constexpr size_t kMaxRemoteName = 32;           // key code / key: UTF-8 bytes (= maxNameBytes)
inline constexpr size_t kMaxRemoteKeyText = 16;        // key text: UTF-8 bytes (= BrowserHostInput.maxCharsBytes)
inline constexpr double kMaxRemoteWheel = 10;          // |dx|, |dy| as page fractions (= maxWheel)
inline constexpr int kMaxRemoteMods = 15;              // wire modifiers (input op order: shift 1, control 2, option 4, command 8)
inline constexpr size_t kMaxSelectionBytes = 1 << 20;  // copy/cut reply text (= BrowserSelection.maxBytes)
inline constexpr size_t kMaxRemoteCommands = 8;        // commands on one key (= BrowserRemoteInput.maxCommands)

// The editing commands a remote key may carry (CDP dispatchKeyEvent `commands`, exact case): navigation, deletion,
// selection, selectAll/undo/redo; never clipboard, kill ring or text insertion. Same set as Swift
// `BrowserRemoteInput.allowedCommands` (its `hostAllowlistMatches` test reads kRemoteCommands in remote_input.cc).
std::span<const std::string_view> RemoteCommands();
bool IsAllowedRemoteCommand(std::string_view name);

struct RemoteInputDesc {
  enum class Kind { Mouse, Wheel, Key, Text, Compose, Copy, Cut } kind;
  std::string type;        // CDP: mousePressed|mouseReleased|mouseMoved; keyDown|keyUp|rawKeyDown|char
  std::string button;      // none|left|middle|right
  double x = 0, y = 0;     // CSS px
  double dx = 0, dy = 0;   // CSS px
  int clicks = 0, modifiers = 0, vk = 0;  // modifiers = CDP bitmask (Alt 1, Ctrl 2, Meta 4, Shift 8)
  std::string code, key, text;
  std::vector<std::string> commands;
  int start = 0, end = 0;
  int location = 0;        // key: CDP location (1 left, 2 right modifier; else 0)
};

// A modifier key's DOM code alone (#545; = Swift BrowserRemoteInput.modifierKeys): ShiftLeft/Right, ControlLeft/Right,
// AltLeft/Right, MetaLeft/Right, CapsLock.
bool IsRemoteModifier(std::string_view code);

// Exact key set per type (mouse: type phase button x y clicks mods; wheel: type x y dx dy mods; key: type phase vk code
// key text mods commands; text: type text; compose: type text start end; copy/cut: type); numbers via NumArg, ints
// integral. pane_w/pane_h: pane points; zoom_level: Chromium level (factor 1.2^level). nullopt = invalidRequest.
std::optional<RemoteInputDesc> ParseRemoteInput(const ArgMap& args, double pane_w, double pane_h, double zoom_level);

// Wire modifier bits (shift 1, control 2, option 4, command 8) -> CDP bitmask (Alt 1, Ctrl 2, Meta 4, Shift 8).
int CdpModifiers(int wire);

// Fixed selection script for copy/cut (never takes page input; password fields read as "").
std::string SelectionScript(bool cut);

// UTF-16 code units of s; nullopt when s is not valid UTF-8.
std::optional<size_t> Utf16Length(const std::string& s);

// s cut to at most max bytes at a code point boundary (s is valid UTF-8: the DevTools JSON was parsed by Foundation).
std::string TruncateUtf8(const std::string& s, size_t max);

}  // namespace pbh
