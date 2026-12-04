#include "native_ui.h"

#include <algorithm>
#include <cctype>
#include <cstdio>

#include "page_rules.h"
#include "protocol.h"

namespace pbh {

const char* FileModeName(FileMode mode) {
  switch (mode) {
    case FileMode::Open: return "open";
    case FileMode::Multiple: return "multiple";
    case FileMode::Folder: return "folder";
    case FileMode::Save: return "save";
  }
  return "open";
}

// Broker

std::vector<NativePending> NativeUiBroker::Remove(const std::function<bool(const NativePending&)>& match) {
  std::vector<NativePending> out;
  for (auto it = pending_.begin(); it != pending_.end();) {
    if (match(it->second)) {
      out.push_back(it->second);
      it = pending_.erase(it);
    } else {
      ++it;
    }
  }
  return out;
}

std::vector<NativePending> NativeUiBroker::SetViewer(const std::string& tab, bool attached) {
  if (attached) {
    viewers_[tab] = true;
    return {};
  }
  viewers_.erase(tab);
  return Remove([&](const NativePending& p) { return p.tab == tab; });
}

bool NativeUiBroker::Holding() const {
  return std::any_of(pending_.begin(), pending_.end(), [](const auto& entry) { return entry.second.holds; });
}

NativeBegin NativeUiBroker::Begin(const std::string& tab, NativeKind kind, double now, bool holds) {
  NativeBegin out;
  if (!ViewerAttached(tab)) return out;
  if (holds && kind != NativeKind::Menu) return out;  // only the select/menu kind may hold the main thread
  if (holds && Holding()) return out;  // one nested run loop per host; the held one stays
  if (kind == NativeKind::Menu) {
    out.superseded = Remove([&](const NativePending& p) { return p.tab == tab && p.kind == NativeKind::Menu; });
  } else {
    for (const auto& [id, p] : pending_) {
      if (p.tab == tab && p.kind == kind) return out;
    }
  }
  if (pending_.size() >= kMaxNativePending) return out;
  out.send = true;
  out.id = next_id_++;
  pending_[out.id] = {out.id, tab, kind, now + timeout_, holds};
  return out;
}

std::optional<NativePending> NativeUiBroker::Peek(const std::string& tab, uint64_t id) const {
  auto it = pending_.find(id);
  if (it == pending_.end() || it->second.tab != tab) return std::nullopt;
  return it->second;
}

std::optional<NativePending> NativeUiBroker::Take(const std::string& tab, uint64_t id) {
  std::optional<NativePending> p = Peek(tab, id);
  if (p) pending_.erase(id);
  return p;
}

std::vector<NativePending> NativeUiBroker::CancelTab(const std::string& tab) {
  return Remove([&](const NativePending& p) { return p.tab == tab; });
}

std::vector<NativePending> NativeUiBroker::TabClosed(const std::string& tab) {
  viewers_.erase(tab);
  return CancelTab(tab);
}

std::vector<NativePending> NativeUiBroker::Disconnect() {
  viewers_.clear();
  return Remove([](const NativePending&) { return true; });
}

std::vector<NativePending> NativeUiBroker::Expire(double now) {
  return Remove([&](const NativePending& p) { return p.deadline <= now; });
}

double NativeUiBroker::NextDeadline() const {
  double best = -1;
  for (const auto& [id, p] : pending_) {
    if (best < 0 || p.deadline < best) best = p.deadline;
  }
  return best;
}

// Held <select>

const char* HoldExitName(HoldExit exit) {
  switch (exit) {
    case HoldExit::Spin: return "spin";
    case HoldExit::Chosen: return "chosen";
    case HoldExit::Cancelled: return "cancelled";
    case HoldExit::ViewGone: return "view-gone";
    case HoldExit::Quit: return "quit";
    case HoldExit::Overdue: return "overdue";
  }
  return "spin";
}

bool SelectHold::Start(uintptr_t runner, double now, double limit) {
  if (held() || runner == 0) return false;
  runner_ = runner;
  overdue_ = now + limit;
  ended_ = quit_ = false;
  index_ = -1;
  return true;
}

bool SelectHold::End(uintptr_t runner, int index) {
  if (!held() || runner != runner_ || ended_) return false;
  ended_ = true;
  index_ = index < 0 ? -1 : index;
  return true;
}

void SelectHold::EndAll() { quit_ = true; }

HoldExit SelectHold::Check(double now, bool view_in_window) const {
  if (quit_) return HoldExit::Quit;
  if (!held()) return HoldExit::Spin;  // nothing held: nothing to stop
  if (ended_) return index_ >= 0 ? HoldExit::Chosen : HoldExit::Cancelled;
  if (!view_in_window) return HoldExit::ViewGone;
  if (now >= overdue_) return HoldExit::Overdue;
  return HoldExit::Spin;
}

int SelectHold::choice() const { return ended_ && !quit_ ? index_ : -1; }

void SelectHold::Finish() {
  runner_ = 0;
  ended_ = quit_ = false;
  index_ = -1;
}

SelectHookMode ClassifySelectHook(bool has_class, bool has_method, const char* menu_ivar_type) {
  if (!has_class || !has_method) return SelectHookMode::NotInstalled;
  return menu_ivar_type && menu_ivar_type[0] == '@' ? SelectHookMode::Full : SelectHookMode::PolicyOnly;
}

const char* SelectHookModeName(SelectHookMode mode) {
  switch (mode) {
    case SelectHookMode::NotInstalled: return "not-installed";
    case SelectHookMode::PolicyOnly: return "policy-only";
    case SelectHookMode::Full: return "full";
  }
  return "not-installed";
}

ForeignWindowEnd ForeignWindowEndFor(const std::string& class_name) {
  return class_name == "RenderWidgetPopupWindow" ? ForeignWindowEnd::EscapePopup : ForeignWindowEnd::OrderOut;
}

// Menus

std::string StripMnemonic(const std::string& label) {
  std::string out;
  for (size_t i = 0; i < label.size(); i++) {
    if (label[i] != '&') {
      out.push_back(label[i]);
    } else if (i + 1 < label.size() && label[i + 1] == '&') {
      out.push_back('&');
      i++;
    }
  }
  return out;
}

bool IsRemovedMenuCommand(int cmd) { return cmd == kMenuIdPrint || cmd == kMenuIdViewSource; }

std::vector<MenuItem> FlattenContextMenu(const std::vector<RawMenuItem>& raw) {
  std::vector<MenuItem> out;
  for (const RawMenuItem& r : raw) {
    if (out.size() >= kMaxMenuItems) break;
    if (!r.visible || r.type == RawMenuType::Submenu || r.type == RawMenuType::Other) continue;
    if (r.type == RawMenuType::Separator) {
      if (!out.empty() && !out.back().sep) out.push_back({-1, "", false, false, true});
      continue;
    }
    if (IsRemovedMenuCommand(r.cmd)) continue;
    out.push_back({r.cmd, Clip(StripMnemonic(r.label), kMaxMenuTitle), r.enabled, r.checked, false});
  }
  while (!out.empty() && out.back().sep) out.pop_back();
  return out;
}

namespace {

bool IsFileScheme(const std::string& url) {
  if (url.size() < 5 || url[4] != ':') return false;
  std::string s = url.substr(0, 4);
  for (char& c : s) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
  return s == "file";
}

}  // namespace

std::vector<MenuItem> WithLinkItems(std::vector<MenuItem> items, const std::string& link) {
  if (link.empty() || link.size() > kMaxMenuCopy) return items;
  std::vector<MenuItem> out;
  if (IsHttpScheme(link) || IsFileScheme(link)) out.push_back({kMenuIdOpenLinkNewTab, "Open Link in New Tab", true, false, false});
  out.push_back({kMenuIdCopyLink, "Copy Link", true, false, false, link});
  if (!items.empty()) out.push_back({-1, "", false, false, true});
  for (MenuItem& m : items) {
    if (out.size() >= kMaxMenuItems) break;
    out.push_back(std::move(m));
  }
  while (!out.empty() && out.back().sep) out.pop_back();
  return out;
}

bool IsLinkMenuCommand(int cmd) { return cmd == kMenuIdOpenLinkNewTab || cmd == kMenuIdCopyLink; }

std::vector<MenuItem> SelectMenuItems(const std::vector<RawMenuItem>& raw) {
  std::vector<MenuItem> out;
  for (size_t i = 0; i < raw.size() && out.size() < kMaxMenuItems; i++) {
    const RawMenuItem& r = raw[i];
    bool sep = r.type == RawMenuType::Separator;
    out.push_back({static_cast<int>(i), sep ? "" : Clip(r.label, kMaxMenuTitle), r.enabled && r.visible && !sep, r.checked, sep});
  }
  return out;
}

std::optional<int> MenuChoice(const std::vector<MenuItem>& items, int64_t index) {
  if (index < 0 || index >= static_cast<int64_t>(items.size())) return std::nullopt;
  const MenuItem& item = items[static_cast<size_t>(index)];
  if (item.sep || !item.enabled) return std::nullopt;
  return item.cmd;
}

// Files

namespace {

std::string Trim(const std::string& s) {
  size_t b = s.find_first_not_of(' ');
  if (b == std::string::npos) return "";
  return s.substr(b, s.find_last_not_of(' ') - b + 1);
}

bool IsExtension(const std::string& e) {
  if (e.empty() || e.size() > 16 || e[0] == '.') return false;
  return std::all_of(e.begin(), e.end(), [](char c) {
    return (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '+' || c == '_' || c == '-' || c == '.';
  });
}

}  // namespace

std::vector<std::string> NormalizeExtensions(const std::vector<std::string>& filters, const std::vector<std::string>& extensions) {
  std::vector<std::string> out;
  for (size_t i = 0; i < filters.size(); i++) {
    std::string list = i < extensions.size() && !extensions[i].empty() ? extensions[i]
                       : (!filters[i].empty() && filters[i][0] == '.' ? filters[i] : "");
    bool any = false;
    size_t start = 0;
    while (start <= list.size()) {
      size_t end = list.find(';', start);
      if (end == std::string::npos) end = list.size();
      std::string e = Trim(list.substr(start, end - start));
      while (!e.empty() && (e[0] == '*' || e[0] == '.')) e.erase(0, 1);
      for (char& c : e) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
      if (IsExtension(e)) {
        any = true;
        if (std::find(out.begin(), out.end(), e) == out.end()) out.push_back(e);
      }
      start = end + 1;
    }
    if (!any) return {};
  }
  if (out.size() > kMaxFileExts) return {};
  return out;
}

std::string DefaultFileName(const std::string& path) {
  size_t slash = path.find_last_of('/');
  std::string name = slash == std::string::npos ? path : path.substr(slash + 1);
  return Clip(name, kMaxFileName);
}

// Permissions

namespace {

// Index = bit of cef_permission_request_types_t (CEF 156; host_app.mm static_asserts the ones it names).
constexpr const char* kPromptNames[] = {
    "ar", "camera-ptz", "camera", "captured-surface-control", "clipboard", "top-level-storage-access", "disk-quota",
    "local-fonts", "geolocation", "hand-tracking", "identity-provider", "idle-detection", "microphone", "midi",
    "downloads", "notifications", "keyboard-lock", "pointer-lock", "protected-media", "protocol-handler",
    "storage-access", "vr", "app-install", "window-management", "file-system", "local-network-access",
    "local-network", "loopback-network", "sensors", "ambient-login",
};
// cef_media_access_permission_types_t.
constexpr const char* kMediaNames[] = {"microphone", "camera", "screen-audio", "screen"};

template <size_t N>
std::vector<std::string> Kinds(uint32_t bits, const char* const (&names)[N]) {
  std::vector<std::string> out;
  bool other = false;
  for (uint32_t bit = 0; bit < 32; bit++) {
    if (!(bits & (1u << bit))) continue;
    if (bit >= N) {
      other = true;
      continue;
    }
    std::string name = names[bit];
    if (std::find(out.begin(), out.end(), name) == out.end()) out.push_back(name);
  }
  if (other) out.push_back("other");
  return out;
}

}  // namespace

std::vector<std::string> PromptPermissionKinds(uint32_t bits) { return Kinds(bits, kPromptNames); }
std::vector<std::string> MediaPermissionKinds(uint32_t bits) { return Kinds(bits, kMediaNames); }

// Geometry

NativeRect ParkedFrame(const std::vector<NativeRect>& screens, double w, double h) {
  double right = 0, bottom = 0;
  for (size_t i = 0; i < screens.size(); i++) {
    const NativeRect& s = screens[i];
    right = i == 0 ? s.x + s.w : std::max(right, s.x + s.w);
    bottom = i == 0 ? s.y : std::min(bottom, s.y);
  }
  return {right + kParkGap, bottom - h - kParkGap, w, h};
}

NativeRect FlipToTopLeft(NativeRect r, double height) { return {r.x, height - r.y - r.h, r.w, r.h}; }

// Events

namespace {

std::string Decimal(double v) {
  char b[64];
  std::snprintf(b, sizeof b, "%.15g", v);
  return b;
}

const char* Bool(bool b) { return b ? "true" : "false"; }

// Plain unsigned decimal of at most `max_digits` digits, no leading zero.
bool PlainUnsigned(const std::string& s, size_t max_digits, uint64_t* out) {
  if (s.empty() || s.size() > max_digits || (s.size() > 1 && s[0] == '0')) return false;
  uint64_t v = 0;
  for (char c : s) {
    if (c < '0' || c > '9') return false;
    uint64_t d = static_cast<uint64_t>(c - '0');
    if (v > (static_cast<uint64_t>(INT64_MAX) - d) / 10) return false;
    v = v * 10 + d;
  }
  *out = v;
  return true;
}

}  // namespace

std::string MenuItemsJson(const std::vector<MenuItem>& items) {
  std::string out = "[";
  for (size_t i = 0; i < items.size(); i++) {
    const MenuItem& m = items[i];
    if (i) out += ",";
    out += "{\"cmd\":" + std::to_string(m.cmd) + ",\"title\":" + JsonQuote(m.title) + ",\"enabled\":" + Bool(m.enabled) +
           ",\"checked\":" + Bool(m.checked) + ",\"sep\":" + Bool(m.sep) +
           (m.copy.empty() ? "" : ",\"copy\":" + JsonQuote(m.copy)) + "}";
  }
  return out + "]";
}

std::string StringsJson(const std::vector<std::string>& items) {
  std::string out = "[";
  for (size_t i = 0; i < items.size(); i++) out += (i ? "," : "") + JsonQuote(items[i]);
  return out + "]";
}

NativeArgs ContextMenuEvent(uint64_t id, int x, int y, const std::vector<MenuItem>& items) {
  return {{"kind", "context"}, {"id", std::to_string(id)}, {"x", std::to_string(x)}, {"y", std::to_string(y)},
          {"items", MenuItemsJson(items)}};
}

NativeArgs SelectMenuEvent(uint64_t id, NativeRect pane, double font_size, int selected, const std::vector<MenuItem>& items) {
  NativeArgs a = {{"kind", "select"}, {"id", std::to_string(id)}, {"x", Decimal(pane.x)}, {"y", Decimal(pane.y)},
                  {"w", Decimal(pane.w)}, {"h", Decimal(pane.h)}, {"items", MenuItemsJson(items)}};
  if (font_size > 0) a["font"] = Decimal(font_size);
  if (selected >= 0 && static_cast<size_t>(selected) < items.size()) a["selected"] = std::to_string(selected);
  return a;
}

NativeArgs FileEvent(uint64_t id, FileMode mode, const std::string& title, const std::string& default_name,
                     const std::vector<std::string>& exts) {
  NativeArgs a = {{"id", std::to_string(id)}, {"mode", FileModeName(mode)}, {"exts", StringsJson(exts)}};
  if (!title.empty()) a["title"] = Clip(title, kMaxMenuTitle);
  // Save only, a file name only, never a directory of this Mac (measured CEF 156: an open chooser's default path is the
  // last directory, e.g. the home folder, whose last component is the user's name).
  if (mode == FileMode::Save) {
    if (std::string name = DefaultFileName(default_name); !name.empty()) a["default"] = name;
  }
  return a;
}

NativeArgs PermissionEvent(uint64_t id, const std::string& origin, const std::vector<std::string>& kinds) {
  return {{"id", std::to_string(id)}, {"origin", ClipEventUrl(origin)}, {"kinds", StringsJson(kinds)}};
}

NativeArgs CancelledEvent(uint64_t id) { return {{"id", std::to_string(id)}}; }

// Answers

std::optional<NativeAnswer> ParseNativeAnswer(NativeKind kind, FileMode mode, size_t item_count, const NativeArgs& args) {
  if (args.size() != 2 || !args.count("id")) return std::nullopt;
  NativeAnswer a;
  if (auto d = args.find("dismiss"); d != args.end()) {
    if (d->second != "true") return std::nullopt;
    a.dismiss = true;
    return a;
  }
  const char* field = kind == NativeKind::Menu ? "index" : kind == NativeKind::File ? "paths" : "allow";
  if (!args.count(field)) return std::nullopt;
  const std::string& v = args.at(field);
  switch (kind) {
    case NativeKind::Menu: {
      if (v == "-1") return a;
      uint64_t n = 0;
      if (!PlainUnsigned(v, 9, &n) || n >= item_count) return std::nullopt;
      a.index = static_cast<int64_t>(n);
      return a;
    }
    case NativeKind::File: {
      if (!ParseStringArray(v, kMaxFilePaths, kMaxFilePath, &a.paths)) return std::nullopt;
      if (mode != FileMode::Multiple && a.paths.size() > 1) return std::nullopt;
      for (const std::string& p : a.paths) {
        if (p.empty() || p[0] != '/' || p.find('\0') != std::string::npos) return std::nullopt;
      }
      return a;
    }
    case NativeKind::Permission:
      if (v != "true" && v != "false") return std::nullopt;
      a.allow = v == "true";
      return a;
  }
  return std::nullopt;
}

std::optional<uint64_t> NativeIdArg(const NativeArgs& args) {
  auto it = args.find("id");
  uint64_t id = 0;
  if (it == args.end() || !PlainUnsigned(it->second, 19, &id) || id == 0) return std::nullopt;
  return id;
}

std::optional<bool> ViewerArg(const NativeArgs& args) {
  auto it = args.find("attached");
  if (args.size() != 1 || it == args.end() || (it->second != "true" && it->second != "false")) return std::nullopt;
  return it->second == "true";
}

}  // namespace pbh
