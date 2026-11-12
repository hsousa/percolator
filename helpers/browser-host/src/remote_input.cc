#include "remote_input.h"

#include <cmath>
#include <initializer_list>
#include <string_view>
#include <utility>

#include "utf8.h"

namespace pbh {
namespace {

// Exactly these keys, nothing else.
bool ExactKeys(const ArgMap& args, std::initializer_list<const char*> keys) {
  if (args.size() != keys.size()) return false;
  for (const char* k : keys) {
    if (args.find(k) == args.end()) return false;
  }
  return true;
}

const std::string& At(const ArgMap& args, const char* key) { return args.find(key)->second; }

// Required number (NumArg: finite decimal text).
bool Num(const ArgMap& args, const char* key, double* out) {
  bool present = false;
  return NumArg(args, key, out, &present) && present;
}

bool Fraction(const ArgMap& args, const char* key, double* out) {
  return Num(args, key, out) && *out >= 0 && *out <= 1;
}

bool Int(const ArgMap& args, const char* key, int lo, int hi, int* out) {
  double d = 0;
  if (!Num(args, key, &d) || d != std::floor(d) || d < lo || d > hi) return false;
  *out = static_cast<int>(d);
  return true;
}

// Wire modifiers (the `input` op's order: shift 1, control 2, option 4, command 8) -> CDP bitmask (Alt 1, Ctrl 2, Meta 4,
// Shift 8). The one place the two conventions meet.
bool Mods(const ArgMap& args, int* out) {
  int wire = 0;
  if (!Int(args, "mods", 0, kMaxRemoteMods, &wire)) return false;
  *out = CdpModifiers(wire);
  return true;
}

bool ValidUtf8(const std::string& s) { return Utf16Length(s).has_value(); }

// key code / key name: <= kMaxRemoteName bytes, valid UTF-8, no C0 or DEL.
bool Name(const std::string& s) {
  if (s.size() > kMaxRemoteName || !ValidUtf8(s)) return false;
  for (char c : s) {
    auto b = static_cast<unsigned char>(c);
    if (b < 0x20 || b == 0x7F) return false;
  }
  return true;
}

bool Commands(const std::string& s, std::vector<std::string>* out) {
  out->clear();
  if (s.empty()) return true;
  size_t i = 0;
  while (true) {
    size_t comma = s.find(',', i);
    std::string item = s.substr(i, comma == std::string::npos ? std::string::npos : comma - i);
    if (!IsAllowedRemoteCommand(item) || out->size() >= kMaxRemoteCommands) return false;
    for (const std::string& seen : *out) {
      if (seen == item) return false;
    }
    out->push_back(std::move(item));
    if (comma == std::string::npos) return true;
    i = comma + 1;
  }
}

// One quoted name per entry: BrowserRemoteInputTests.hostAllowlistMatches reads this array's string literals.
constexpr std::string_view kRemoteCommands[] = {
    "selectAll", "undo", "redo",
    "deleteBackward", "deleteForward", "deleteBackwardByDecomposingPreviousCharacter", "deleteWordBackward",
    "deleteWordForward", "deleteToBeginningOfLine", "deleteToEndOfLine", "deleteToBeginningOfParagraph",
    "deleteToEndOfParagraph",
    "moveUp", "moveDown", "moveLeft", "moveRight", "moveForward", "moveBackward", "moveWordLeft", "moveWordRight",
    "moveWordForward", "moveWordBackward", "moveToBeginningOfLine", "moveToEndOfLine", "moveToLeftEndOfLine",
    "moveToRightEndOfLine", "moveToBeginningOfParagraph", "moveToEndOfParagraph", "moveToBeginningOfDocument",
    "moveToEndOfDocument",
    "moveUpAndModifySelection", "moveDownAndModifySelection", "moveLeftAndModifySelection",
    "moveRightAndModifySelection", "moveForwardAndModifySelection", "moveBackwardAndModifySelection",
    "moveWordLeftAndModifySelection", "moveWordRightAndModifySelection", "moveWordForwardAndModifySelection",
    "moveWordBackwardAndModifySelection", "moveToBeginningOfLineAndModifySelection",
    "moveToEndOfLineAndModifySelection", "moveToLeftEndOfLineAndModifySelection",
    "moveToRightEndOfLineAndModifySelection", "moveToBeginningOfParagraphAndModifySelection",
    "moveToEndOfParagraphAndModifySelection", "moveToBeginningOfDocumentAndModifySelection",
    "moveToEndOfDocumentAndModifySelection",
    "moveParagraphForwardAndModifySelection", "moveParagraphBackwardAndModifySelection",
    "pageUp", "pageDown", "pageUpAndModifySelection", "pageDownAndModifySelection", "scrollPageUp", "scrollPageDown",
    "scrollLineUp", "scrollLineDown", "scrollToBeginningOfDocument", "scrollToEndOfDocument"};

}  // namespace

std::span<const std::string_view> RemoteCommands() { return kRemoteCommands; }

bool IsAllowedRemoteCommand(std::string_view name) {
  for (std::string_view c : kRemoteCommands) {
    if (c == name) return true;
  }
  return false;
}

namespace {

// Modifier code -> its key name (= Swift BrowserRemoteInput.modifierKeys), "" for other codes.
std::string_view ModifierName(std::string_view code) {
  static constexpr std::pair<std::string_view, std::string_view> kModifiers[] = {
      {"ShiftLeft", "Shift"}, {"ShiftRight", "Shift"}, {"ControlLeft", "Control"}, {"ControlRight", "Control"},
      {"AltLeft", "Alt"},     {"AltRight", "Alt"},     {"MetaLeft", "Meta"},       {"MetaRight", "Meta"},
      {"CapsLock", "CapsLock"}};
  for (const auto& [c, name] : kModifiers) {
    if (c == code) return name;
  }
  return {};
}

}  // namespace

bool IsRemoteModifier(std::string_view code) { return !ModifierName(code).empty(); }

int CdpModifiers(int wire) {
  return ((wire & 1) ? 8 : 0) | ((wire & 2) ? 2 : 0) | ((wire & 4) ? 1 : 0) | ((wire & 8) ? 4 : 0);
}

std::optional<size_t> Utf16Length(const std::string& s) {
  std::string_view v(s);
  size_t i = 0, units = 0;
  while (i < v.size()) {
    uint32_t cp = 0;
    if (!utf8::Next(v, i, cp)) return std::nullopt;
    units += cp > 0xFFFF ? 2 : 1;
  }
  return units;
}

std::string TruncateUtf8(const std::string& s, size_t max) {
  if (s.size() <= max) return s;
  size_t n = max;
  // Back off continuation bytes (10xxxxxx) so the cut lands on a lead byte.
  while (n > 0 && (static_cast<unsigned char>(s[n]) & 0xC0) == 0x80) --n;
  return s.substr(0, n);
}

std::optional<RemoteInputDesc> ParseRemoteInput(const ArgMap& args, double pane_w, double pane_h, double zoom_level) {
  if (!std::isfinite(pane_w) || !std::isfinite(pane_h) || pane_w < 0 || pane_h < 0 || !std::isfinite(zoom_level) ||
      std::abs(zoom_level) > kMaxZoomLevel) {
    return std::nullopt;
  }
  auto type_it = args.find("type");
  if (type_it == args.end()) return std::nullopt;
  const std::string& type = type_it->second;
  const double factor = std::pow(1.2, zoom_level);
  RemoteInputDesc d{};
  using K = RemoteInputDesc::Kind;

  if (type == "mouse") {
    if (!ExactKeys(args, {"type", "phase", "button", "x", "y", "clicks", "mods"})) return std::nullopt;
    const std::string& phase = At(args, "phase");
    const std::string& button = At(args, "button");
    double fx = 0, fy = 0;
    if (button != "none" && button != "left" && button != "middle" && button != "right") return std::nullopt;
    if (!Fraction(args, "x", &fx) || !Fraction(args, "y", &fy) || !Int(args, "clicks", 0, 3, &d.clicks) ||
        !Mods(args, &d.modifiers)) {
      return std::nullopt;
    }
    if (phase == "down" || phase == "up") {
      if (button == "none" || d.clicks < 1) return std::nullopt;
      d.type = phase == "down" ? "mousePressed" : "mouseReleased";
    } else if (phase == "move") {
      if (d.clicks != 0) return std::nullopt;
      d.type = "mouseMoved";
    } else {
      return std::nullopt;  // drags and anything else: refused
    }
    d.kind = K::Mouse;
    d.button = button;
    d.x = fx * pane_w / factor;
    d.y = fy * pane_h / factor;
    return d;
  }
  if (type == "wheel") {
    if (!ExactKeys(args, {"type", "x", "y", "dx", "dy", "mods"})) return std::nullopt;
    double fx = 0, fy = 0, fdx = 0, fdy = 0;
    if (!Fraction(args, "x", &fx) || !Fraction(args, "y", &fy) || !Num(args, "dx", &fdx) || !Num(args, "dy", &fdy) ||
        std::abs(fdx) > kMaxRemoteWheel || std::abs(fdy) > kMaxRemoteWheel ||
        !Mods(args, &d.modifiers)) {
      return std::nullopt;
    }
    d.kind = K::Wheel;
    d.x = fx * pane_w / factor;
    d.y = fy * pane_h / factor;
    d.dx = fdx * pane_w / factor;
    d.dy = fdy * pane_h / factor;
    return d;
  }
  if (type == "key") {
    if (!ExactKeys(args, {"type", "phase", "vk", "code", "key", "text", "mods", "commands"})) return std::nullopt;
    const std::string& phase = At(args, "phase");
    d.code = At(args, "code");
    d.key = At(args, "key");
    d.text = At(args, "text");
    if (!Int(args, "vk", 0, 255, &d.vk) || !Mods(args, &d.modifiers) || !Name(d.code) ||
        !Name(d.key) || d.text.size() > kMaxRemoteKeyText || !ValidUtf8(d.text) ||
        !Commands(At(args, "commands"), &d.commands)) {
      return std::nullopt;
    }
    // A modifier key alone (#545): exactly its own down/up, no text or commands (the daemon takes no tab over for it).
    if (std::string_view name = ModifierName(d.code); !name.empty()) {
      if (d.key != name || !d.text.empty() || !d.commands.empty() || phase == "char") return std::nullopt;
      if (d.code.ends_with("Left")) d.location = 1;
      else if (d.code.ends_with("Right")) d.location = 2;
    }
    if (phase == "down") d.type = d.text.empty() ? "rawKeyDown" : "keyDown";
    else if (phase == "up") d.type = "keyUp";
    else if (phase == "char") d.type = "char";
    else return std::nullopt;
    d.kind = K::Key;
    return d;
  }
  if (type == "text") {
    if (!ExactKeys(args, {"type", "text"})) return std::nullopt;
    d.text = At(args, "text");
    if (d.text.size() > kMaxRemoteText || !ValidUtf8(d.text)) return std::nullopt;
    d.kind = K::Text;
    return d;
  }
  if (type == "compose") {
    if (!ExactKeys(args, {"type", "text", "start", "end"})) return std::nullopt;
    d.text = At(args, "text");
    if (d.text.size() > kMaxRemoteCompose) return std::nullopt;
    std::optional<size_t> units = Utf16Length(d.text);
    if (!units || !Int(args, "start", 0, static_cast<int>(*units), &d.start) ||
        !Int(args, "end", d.start, static_cast<int>(*units), &d.end)) {
      return std::nullopt;
    }
    d.kind = K::Compose;
    return d;
  }
  if (type == "copy" || type == "cut") {
    if (args.size() != 1) return std::nullopt;
    d.kind = type == "copy" ? K::Copy : K::Cut;
    return d;
  }
  return std::nullopt;
}

std::string SelectionScript(bool cut) {
  // Cut deletes only after the returned text is known complete: over 1 MiB UTF-16 units it returns '' and deletes nothing.
  std::string s =
      "(()=>{const a=document.activeElement;const f=a&&(a.tagName==='TEXTAREA'||(a.tagName==='INPUT'&&"
      "/^(text|search|url|tel|email|password)$/i.test(a.type)));if(f&&a.type.toLowerCase()==='password')return '';"
      "const L=1048576;let t='';if(f&&a.selectionStart!=null){t=a.value.slice(a.selectionStart,a.selectionEnd);";
  if (cut) s += "if(t.length>L)return '';"
                "if(t&&!a.readOnly&&!a.disabled){a.setRangeText('',a.selectionStart,a.selectionEnd,'end');"
                "a.dispatchEvent(new InputEvent('input',{bubbles:true,inputType:'deleteByCut'}));}";
  s += "}else{const g=getSelection();t=g?String(g):'';";
  if (cut) s += "if(t.length>L)return '';if(t&&a&&a.isContentEditable)document.execCommand('delete');";
  s += "}return t.slice(0,L).toWellFormed();})()";
  return s;
}

}  // namespace pbh
