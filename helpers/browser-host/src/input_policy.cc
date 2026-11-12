#include "input_policy.h"

#include <algorithm>
#include <cmath>
#include <initializer_list>
#include <string_view>

#include "utf8.h"

namespace pbh {
namespace {

constexpr uint16_t kFunctionKeys[] = {0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F,
                                      0x73, 0x74, 0x75, 0x77, 0x79, 0x7B, 0x7C, 0x7D, 0x7E};

bool Within(const ArgMap& args, std::initializer_list<const char*> allowed) {
  for (const auto& [k, v] : args) {
    bool known = false;
    for (const char* a : allowed) known = known || k == a;
    if (!known) return false;
    if (k == "calls") continue;  // existing validation
    size_t cap = (k == "chars" || k == "charsIgnoring") ? kMaxInputChars : kMaxInputArg;
    if (v.size() > cap) return false;
  }
  return true;
}

const std::string* Get(const ArgMap& args, const char* key) {
  auto it = args.find(key);
  return it == args.end() ? nullptr : &it->second;
}

// Digits only, no sign/space/underscore; <= max.
bool UIntArg(const std::string& v, unsigned long max, unsigned long* out) {
  if (v.empty() || v.size() > 10) return false;
  unsigned long n = 0;
  for (char c : v) {
    if (c < '0' || c > '9') return false;
    n = n * 10 + static_cast<unsigned long>(c - '0');
  }
  if (n > max) return false;
  *out = n;
  return true;
}

bool ModsArg(const ArgMap& args, unsigned* out) {
  *out = 0;
  const std::string* v = Get(args, "mods");
  if (!v) return true;
  unsigned long n = 0;
  if (!UIntArg(*v, kModsMask, &n)) return false;
  *out = static_cast<unsigned>(n);
  return true;
}

bool BoolArg(const ArgMap& args, const char* key, bool* out) {
  *out = false;
  const std::string* v = Get(args, key);
  if (!v) return true;
  if (*v == "true") *out = true;
  else if (*v != "false") return false;
  return true;
}

bool CharsOk(const std::string& s, bool functionKey) {
  if (s.size() > kMaxInputChars) return false;
  size_t i = 0;
  while (i < s.size()) {
    uint32_t cp = 0;
    if (!utf8::Next(s, i, cp)) return false;
    if (cp < 0x20 && cp != '\r' && cp != '\t') return false;
    if (cp >= 0x80 && cp <= 0x9F) return false;
    if (cp >= 0xF700 && cp <= 0xF8FF && !functionKey) return false;
  }
  return true;
}

// Required coordinate, clamped to [0, limit].
bool CoordArg(const ArgMap& args, const char* key, double limit, double* out) {
  double d = 0;
  bool present = false;
  if (!NumArg(args, key, &d, &present) || !present) return false;
  *out = d <= 0 ? 0.0 : std::min(d, limit);
  return true;
}

bool OptDelta(const ArgMap& args, const char* key, double* out) {
  double d = 0;
  bool present = false;
  if (!NumArg(args, key, &d, &present)) return false;
  *out = present ? std::min(std::max(d, -kMaxScrollDelta), kMaxScrollDelta) : 0;
  return true;
}

// `-`? then `0` or a digit run without a leading zero, then optional `.` + >= 1 digit (no exponent, `+`, inf/nan).
bool PlainDecimal(const std::string& v) {
  size_t i = v.size() > 0 && v[0] == '-' ? 1 : 0;
  auto digit = [&](size_t k) { return k < v.size() && v[k] >= '0' && v[k] <= '9'; };
  if (!digit(i)) return false;
  if (v[i] == '0' && digit(i + 1)) return false;
  while (digit(i)) ++i;
  if (i == v.size()) return true;
  if (v[i] != '.' || !digit(i + 1)) return false;
  ++i;
  while (digit(i)) ++i;
  return i == v.size();
}

bool ValidBounds(double w, double h) { return std::isfinite(w) && std::isfinite(h) && w >= 0 && h >= 0; }

}  // namespace

bool IsFunctionKeyCode(uint16_t code) {
  return std::find(std::begin(kFunctionKeys), std::end(kFunctionKeys), code) != std::end(kFunctionKeys);
}

bool IsAllowedKeyCode(uint16_t code) {
  if (code <= 0x32) return true;  // ANSI letters, digits, punctuation (0x24 return, 0x30 tab, 0x31 space)
  if (code == 0x33 || code == 0x35) return true;  // delete, escape
  if (code >= 0x41 && code <= 0x5C) return true;  // keypad
  return ModifierKeyBit(code) != 0 || IsFunctionKeyCode(code);
}

unsigned ModifierKeyBit(uint16_t code) {
  switch (code) {
    case 0x36: case 0x37: return 8;   // right ⌘, ⌘
    case 0x38: case 0x3C: return 1;   // ⇧, right ⇧
    case 0x39: return 16;             // Caps Lock
    case 0x3A: case 0x3D: return 4;   // ⌥, right ⌥
    case 0x3B: case 0x3E: return 2;   // ⌃, right ⌃
    default: return 0;
  }
}

bool ShouldEmitKeyUnhandled(uint16_t code) { return IsAllowedKeyCode(code) && ModifierKeyBit(code) == 0; }

std::optional<KeyDesc> ParseKey(const ArgMap& args) {
  if (!Within(args, {"type", "phase", "code", "chars", "charsIgnoring", "mods", "repeat", "calls"})) return std::nullopt;
  KeyDesc k;
  const std::string* phase = Get(args, "phase");
  if (!phase || (*phase != "down" && *phase != "up")) return std::nullopt;
  k.down = *phase == "down";
  const std::string* code = Get(args, "code");
  unsigned long c = 0;
  if (!code || !UIntArg(*code, 0xFFFF, &c) || !IsAllowedKeyCode(static_cast<uint16_t>(c))) return std::nullopt;
  k.code = static_cast<uint16_t>(c);
  if (const std::string* s = Get(args, "chars")) k.chars = *s;
  if (const std::string* s = Get(args, "charsIgnoring")) k.charsIgnoring = *s;
  bool fn = IsFunctionKeyCode(k.code);
  if (!CharsOk(k.chars, fn) || !CharsOk(k.charsIgnoring, fn)) return std::nullopt;
  if (!ModsArg(args, &k.mods) || !BoolArg(args, "repeat", &k.repeat)) return std::nullopt;
  if (unsigned bit = ModifierKeyBit(k.code)) {
    if (!k.chars.empty() || !k.charsIgnoring.empty() || k.repeat || Get(args, "calls")) return std::nullopt;
    if (k.down != ((k.mods & bit) != 0)) return std::nullopt;
  }
  return k;
}

std::optional<MouseDesc> ParseMouse(const ArgMap& args, double w, double h) {
  if (!ValidBounds(w, h)) return std::nullopt;
  if (!Within(args, {"type", "phase", "button", "x", "y", "clicks", "mods"})) return std::nullopt;
  MouseDesc m;
  const std::string* phase = Get(args, "phase");
  if (!phase) return std::nullopt;
  if (*phase == "down") m.phase = MousePhase::Down;
  else if (*phase == "up") m.phase = MousePhase::Up;
  else if (*phase == "move") m.phase = MousePhase::Move;
  else if (*phase == "drag") m.phase = MousePhase::Drag;
  else return std::nullopt;
  if (const std::string* b = Get(args, "button")) {
    if (*b == "left") m.button = MouseButton::Left;
    else if (*b == "right") m.button = MouseButton::Right;
    else if (*b == "other") m.button = MouseButton::Other;
    else return std::nullopt;
  }
  if (!CoordArg(args, "x", w, &m.x) || !CoordArg(args, "y", h, &m.y)) return std::nullopt;
  if (const std::string* c = Get(args, "clicks")) {
    unsigned long n = 0;
    if (!UIntArg(*c, 3, &n) || n < 1) return std::nullopt;
    m.clicks = static_cast<int>(n);
  }
  if (!ModsArg(args, &m.mods)) return std::nullopt;
  return m;
}

std::optional<ScrollDesc> ParseScroll(const ArgMap& args, double w, double h) {
  if (!ValidBounds(w, h)) return std::nullopt;
  if (!Within(args, {"type", "x", "y", "dx", "dy", "precise", "momentum", "phase", "mods"})) return std::nullopt;
  ScrollDesc s;
  if (!CoordArg(args, "x", w, &s.x) || !CoordArg(args, "y", h, &s.y)) return std::nullopt;
  if (!OptDelta(args, "dx", &s.dx) || !OptDelta(args, "dy", &s.dy)) return std::nullopt;
  if (!BoolArg(args, "precise", &s.precise) || !ModsArg(args, &s.mods)) return std::nullopt;
  if (const std::string* m = Get(args, "momentum")) {
    if (*m == "none") s.momentum = ScrollMomentum::None;
    else if (*m == "begin") s.momentum = ScrollMomentum::Begin;
    else if (*m == "change") s.momentum = ScrollMomentum::Change;
    else if (*m == "end") s.momentum = ScrollMomentum::End;
    else return std::nullopt;
  }
  if (const std::string* p = Get(args, "phase")) {
    if (*p == "none") s.phase = ScrollPhase::None;
    else if (*p == "begin") s.phase = ScrollPhase::Begin;
    else if (*p == "change") s.phase = ScrollPhase::Change;
    else if (*p == "end") s.phase = ScrollPhase::End;
    else if (*p == "cancel") s.phase = ScrollPhase::Cancel;
    else return std::nullopt;
  }
  return s;
}

std::optional<MagnifyDesc> ParseMagnify(const ArgMap& args, double w, double h) {
  if (!ValidBounds(w, h)) return std::nullopt;
  if (!Within(args, {"type", "phase", "x", "y", "magnification", "mods"})) return std::nullopt;
  MagnifyDesc g;
  const std::string* phase = Get(args, "phase");
  if (!phase) return std::nullopt;
  if (*phase == "begin") g.phase = MagnifyPhase::Begin;
  else if (*phase == "change") g.phase = MagnifyPhase::Change;
  else if (*phase == "end") g.phase = MagnifyPhase::End;
  else if (*phase == "cancel") g.phase = MagnifyPhase::Cancel;
  else return std::nullopt;
  if (!CoordArg(args, "x", w, &g.x) || !CoordArg(args, "y", h, &g.y)) return std::nullopt;
  const std::string* mag = Get(args, "magnification");
  if (!mag || !PlainDecimal(*mag)) return std::nullopt;
  double m = 0;
  bool present = false;
  if (!NumArg(args, "magnification", &m, &present) || !present || !(m >= kMinMagnification && m <= kMaxMagnification)) {
    return std::nullopt;
  }
  g.magnification = m == 0 ? 0.0 : m;  // "-0" -> +0
  if (!ModsArg(args, &g.mods)) return std::nullopt;
  return g;
}

}  // namespace pbh
