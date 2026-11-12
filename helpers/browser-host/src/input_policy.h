// Pure validation of the host's `input` descriptions (key / mouse / scroll / magnify) (#341, #345). tab.mm only
// converts the result to NSEvents. Any violation (unknown arg, bad number, out-of-table key code, oversized value) -> nullopt.
#pragma once

#include <cstdint>
#include <optional>
#include <string>

#include "args.h"

namespace pbh {

constexpr size_t kMaxInputArg = 64;    // every input arg, bytes
constexpr size_t kMaxInputChars = 16;  // chars / charsIgnoring, bytes
constexpr double kMaxScrollDelta = 10000;
// Per magnify event, = Swift BrowserHostInput.minMagnification/maxMagnification. Chromium applies factor 1+m, so m <= -1
// would be a zero/negative zoom factor.
constexpr double kMinMagnification = -0.99;
constexpr double kMaxMagnification = 10;

// Modifier bitmask: shift=1, control=2, option=4, command=8, Caps Lock on=16 (#373).
constexpr unsigned kModsMask = 31;

struct KeyDesc {
  bool down = false;
  uint16_t code = 0;
  std::string chars, charsIgnoring;
  unsigned mods = 0;
  bool repeat = false;
};

enum class MousePhase { Down, Up, Move, Drag };
enum class MouseButton { Left, Right, Other };

struct MouseDesc {
  MousePhase phase = MousePhase::Move;
  MouseButton button = MouseButton::Left;
  double x = 0, y = 0;
  int clicks = 1;
  unsigned mods = 0;
};

enum class ScrollMomentum { None, Begin, Change, End };
enum class ScrollPhase { None, Begin, Change, End, Cancel };

struct ScrollDesc {
  double x = 0, y = 0, dx = 0, dy = 0;
  bool precise = false;
  ScrollMomentum momentum = ScrollMomentum::None;
  ScrollPhase phase = ScrollPhase::None;
  unsigned mods = 0;
};

enum class MagnifyPhase { Begin, Change, End, Cancel };

struct MagnifyDesc {
  double x = 0, y = 0, magnification = 0;
  MagnifyPhase phase = MagnifyPhase::Change;
  unsigned mods = 0;
};

// The virtual key codes the host accepts (incl. the modifier keys 0x36-0x3E; no Fn 0x3F, nothing unlisted).
bool IsAllowedKeyCode(uint16_t code);
// A modifier key's mods bit (right ⌘ 0x36 / ⌘ 0x37 = 8, ⇧ 0x38 / 0x3C = 1, Caps Lock 0x39 = 16, ⌥ 0x3A / 0x3D = 4,
// ⌃ 0x3B / 0x3E = 2), else 0. Such a key is a flagsChanged event, never a keyDown/keyUp (#373).
unsigned ModifierKeyBit(uint16_t code);
// Codes whose AppKit characters live in U+F700-F8FF (function, arrow, navigation keys).
bool IsFunctionKeyCode(uint16_t code);
// `key.unhandled` goes back to the viewer for allowed non-modifier codes only.
bool ShouldEmitKeyUnhandled(uint16_t code);

// args: type (ignored), phase=down|up, code, [chars, charsIgnoring, mods, repeat, calls]. `calls` is validated elsewhere.
// A modifier key takes no chars, charsIgnoring, repeat or calls, and is down iff its bit is in mods (Chromium reads a
// flagsChanged event that way: releasing one ⇧ while the other is held is another down).
std::optional<KeyDesc> ParseKey(const ArgMap& args);
// args: type, phase=down|up|move|drag, x, y, [button=left|right|other, clicks 1...3, mods]. x/y clamp to [0,w] / [0,h].
std::optional<MouseDesc> ParseMouse(const ArgMap& args, double w, double h);
// args: type, x, y, [dx, dy (clamped +-10000), precise, momentum, phase, mods]. x/y clamp like the mouse.
std::optional<ScrollDesc> ParseScroll(const ArgMap& args, double w, double h);
// args: type, phase=begin|change|end|cancel, x, y, magnification, [mods] (#345 trackpad pinch). All but mods required;
// x/y clamp like the mouse; magnification = NSEvent.magnification (relative, signed), plain decimal only (`-`? digits
// without a leading zero, optional `.digits`; no exponent/sign `+`/inf/nan), kMinMagnification <= m <= kMaxMagnification
// else refused (never clamped). Unknown field -> nullopt.
std::optional<MagnifyDesc> ParseMagnify(const ArgMap& args, double w, double h);

}  // namespace pbh
