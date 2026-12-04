// Native UI a page asks for (#344): context menus, <select> popups, file choosers, permission requests. Nothing opens
// natively in the host: tab.mm relays each request to the attached viewer (events menu/file/permission) and applies the
// viewer's `answer`, or answers by policy at once (no viewer, a stacked request, a second hold, the host-wide cap, a
// dropped event). A taken <select> is held in a nested run loop (select_hook.mm, SelectHold below); other windows
// Chromium opens on its own are hidden and cancelled (window_guard.mm, ForeignWindowEndFor).
// Pure C++20 (no CEF/AppKit): unit tested by tests/units_tests.cc. Not thread-safe (UI thread only).
#pragma once

#include <cstddef>
#include <cstdint>
#include <functional>
#include <map>
#include <optional>
#include <string>
#include <vector>

namespace pbh {

enum class NativeKind { Menu, File, Permission };  // Menu = context menu or <select> popup
enum class FileMode { Open, Multiple, Folder, Save };
const char* FileModeName(FileMode mode);  // open|multiple|folder|save

inline constexpr double kNativeDeadline = 60;  // seconds an unanswered request lives (`--native-timeout` shortens it)
inline constexpr size_t kMaxNativePending = 64;  // host-wide open requests
inline constexpr size_t kMaxMenuItems = 500;
inline constexpr size_t kMaxMenuTitle = 256;
inline constexpr size_t kMaxFileExts = 64;
inline constexpr size_t kMaxFilePaths = 64;
inline constexpr size_t kMaxFilePath = 4096;
inline constexpr size_t kMaxFileName = 255;
// CEF MENU_ID_PRINT / MENU_ID_VIEW_SOURCE (static_assert in host_app.mm): no print handler, no view-source window.
inline constexpr int kMenuIdPrint = 131;
inline constexpr int kMenuIdViewSource = 132;
// The host's own link items (#1228), CEF MENU_ID_USER_FIRST + n (static_assert in host_app.mm): answered host-side,
// never handed to Chromium's model.
inline constexpr int kMenuIdOpenLinkNewTab = 26500;
inline constexpr int kMenuIdCopyLink = 26501;
// Longest link the menu offers (copy text rides the `menu` event; the daemon refuses an items list over 1 MiB).
inline constexpr size_t kMaxMenuCopy = 65536;
inline constexpr double kParkGap = 1000;  // points between a parked window and the nearest display
// Seconds a held <select> may outlive its request deadline before the hook ends it itself (the broker timer ends it first).
inline constexpr double kHoldGrace = 5;

struct NativePending {
  uint64_t id;
  std::string tab;
  NativeKind kind;
  double deadline;
  bool holds = false;  // a <select> held in the hook's nested run loop
};

struct NativeBegin {
  bool send = false;  // true: send the event with `id`; false: answer by policy now
  uint64_t id = 0;
  std::vector<NativePending> superseded;  // the tab's open menu a new menu replaces: cancel these
};

// Per-tab viewer flag and every open request (id host-global, increasing from 1). Rules: no viewer, the host-wide cap,
// a second file chooser or permission request of a tab, a holding request while one is held (any tab) -> policy; a new
// menu supersedes the tab's open menu (a held <select> included). Every method that ends requests returns them (in id
// order) so the caller cancels their CEF callbacks / ends the hold.
class NativeUiBroker {
 public:
  explicit NativeUiBroker(double timeout = kNativeDeadline) : timeout_(timeout) {}
  double timeout() const { return timeout_; }
  // Detaching ends the tab's open requests.
  std::vector<NativePending> SetViewer(const std::string& tab, bool attached);
  bool ViewerAttached(const std::string& tab) const { return viewers_.count(tab) != 0; }
  // holds: the request keeps the main thread in a nested run loop until it ends (<select>). One per host: nested loops
  // unwind LIFO, so a second one would pin the first (checked before superseding: a refused one ends nothing).
  NativeBegin Begin(const std::string& tab, NativeKind kind, double now, bool holds = false);
  bool Holding() const;  // a holding request is open
  // The open request `id` of `tab` (nullopt: unknown, another tab's, answered, cancelled, expired).
  std::optional<NativePending> Peek(const std::string& tab, uint64_t id) const;
  std::optional<NativePending> Take(const std::string& tab, uint64_t id);
  std::vector<NativePending> CancelTab(const std::string& tab);  // renderer crash: requests end, viewer flag stays
  std::vector<NativePending> TabClosed(const std::string& tab);  // requests end, viewer flag forgotten
  std::vector<NativePending> Disconnect();                       // daemon gone: everything
  std::vector<NativePending> Expire(double now);                 // deadline <= now
  double NextDeadline() const;                                   // < 0: none open
  size_t pending_count() const { return pending_.size(); }

 private:
  std::vector<NativePending> Remove(const std::function<bool(const NativePending&)>& match);

  double timeout_;
  uint64_t next_id_ = 1;
  std::map<uint64_t, NativePending> pending_;
  std::map<std::string, bool> viewers_;  // attached tabs
};

// Why a held <select> loop stops; select_hook.mm asks after every run loop slice. Precedence: Quit, an End (Chosen or
// Cancelled), ViewGone (the popup's view left its window: tab closing), Overdue (now >= start + limit), else Spin.
enum class HoldExit { Spin, Chosen, Cancelled, ViewGone, Quit, Overdue };
const char* HoldExitName(HoldExit exit);  // spin|chosen|cancelled|view-gone|quit|overdue

// The one <select> popup held in the hook's nested run loop (#344), pure state. Start when the handler took the popup;
// End from the answer or any cancel path; EndAll on quit; Check after every slice; Finish when the hook returns.
class SelectHold {
 public:
  // false: one is already held (never nest; the broker refuses first, this is the hook's own guard).
  bool Start(uintptr_t runner, double now, double limit);
  bool held() const { return runner_ != 0; }
  uintptr_t runner() const { return runner_; }
  // Ends the hold of `runner`, choosing menu item `index` (-1 = nothing). false: not the held runner, or already ended.
  bool End(uintptr_t runner, int index);
  void EndAll();  // quit: whatever is held ends with nothing chosen
  HoldExit Check(double now, bool view_in_window) const;
  int choice() const;  // the item to apply when Check says Chosen, else -1
  void Finish();       // the hook returned: nothing held

 private:
  uintptr_t runner_ = 0;
  double overdue_ = 0;
  bool ended_ = false, quit_ = false;
  int index_ = -1;
};

// How the window guard ends a window Chromium ordered in on its own (date/time picker popup: Escape to its web view
// = chooser closed, nothing chosen; anything else: orderOut). Exact class names only.
// What select_hook.mm installs (spec: a missing hook/class logs loudly once, nothing chosen, never native). Full: the
// popup goes to the handler. PolicyOnly: WebMenuRunner's run method exists but `_menu` is missing or not an object
// (`menu_ivar_type` = ivar_getTypeEncoding, nullptr when absent): the method is still replaced and every popup returns at
// once, nothing chosen. NotInstalled: class or method missing (Chromium's own path can't be reached through it either).
enum class SelectHookMode { NotInstalled, PolicyOnly, Full };
SelectHookMode ClassifySelectHook(bool has_class, bool has_method, const char* menu_ivar_type);
const char* SelectHookModeName(SelectHookMode mode);  // not-installed|policy-only|full

enum class ForeignWindowEnd { EscapePopup, OrderOut };
ForeignWindowEnd ForeignWindowEndFor(const std::string& class_name);

enum class RawMenuType { Command, Check, Radio, Separator, Submenu, Other };
struct RawMenuItem {
  RawMenuType type;
  int cmd;
  std::string label;
  bool visible, enabled, checked;
};
// What the viewer gets: `cmd` = the command to run (context) or the popup menu index (<select>). `copy`: text the
// viewer puts on its own pasteboard when the item is chosen (Copy Link; the host never touches a clipboard).
struct MenuItem {
  int cmd;
  std::string title;
  bool enabled, checked, sep;
  std::string copy = {};
};

std::string StripMnemonic(const std::string& label);  // "&&" -> "&", other "&" dropped
bool IsRemovedMenuCommand(int cmd);
// Context menu: submenus/other types skipped, hidden + removed commands dropped, separator runs collapsed, leading and
// trailing separators trimmed, titles mnemonic-stripped and clipped at kMaxMenuTitle, at most kMaxMenuItems.
std::vector<MenuItem> FlattenContextMenu(const std::vector<RawMenuItem>& raw);
// A context menu on a link (`link` = CEF GetLinkUrl, "" otherwise): "Open Link in New Tab" (http/https/file only, what
// a tab may load), "Copy Link" (`copy` = the link), a separator, then `items`, cut to kMaxMenuItems (the page's items
// go, a trailing separator never stays). A link longer than kMaxMenuCopy: `items` unchanged (never a clipped copy).
std::vector<MenuItem> WithLinkItems(std::vector<MenuItem> items, const std::string& link);
bool IsLinkMenuCommand(int cmd);
// <select> popup: one item per menu item, in order (an answer's index is the menu index); hidden = disabled; titles clipped.
std::vector<MenuItem> SelectMenuItems(const std::vector<RawMenuItem>& raw);
// The cmd an answer `index` picks, or nullopt (cancel): -1, out of range, separator, disabled.
std::optional<int> MenuChoice(const std::vector<MenuItem>& items, int64_t index);

// CEF accept_filters + accept_extensions (same size, extensions ";"-joined, may be empty) -> bare lowercase
// extensions, deduped in order. Any filter with no usable extension, or more than kMaxFileExts, widens to {} (any file).
// An extension: 1...16 of [a-z0-9+_-.], not starting with "." (leading "*" and "." stripped first).
std::vector<std::string> NormalizeExtensions(const std::vector<std::string>& filters, const std::vector<std::string>& extensions);
// The last path component only (a save dialog's suggested name; never a directory of this Mac), clipped.
std::string DefaultFileName(const std::string& path);

// Names of cef_permission_request_types_t / cef_media_access_permission_types_t bits, low bit first, deduped; unknown
// bits -> one "other" at the end. Empty for 0.
std::vector<std::string> PromptPermissionKinds(uint32_t bits);
std::vector<std::string> MediaPermissionKinds(uint32_t bits);

struct NativeRect {
  double x, y, w, h;
};
// A w x h frame (bottom-left origin, points) meeting no screen: kParkGap right of the rightmost edge, kParkGap below the
// lowest.
NativeRect ParkedFrame(const std::vector<NativeRect>& screens, double w, double h);
// A rect in bottom-left window space -> top-left pane space of a content view `height` points tall.
NativeRect FlipToTopLeft(NativeRect r, double height);

// Events (data values are strings; lists are JSON text in one value) and their builders.
using NativeArgs = std::map<std::string, std::string>;
inline constexpr const char* kEventMenu = "menu";
inline constexpr const char* kEventFile = "file";
inline constexpr const char* kEventPermission = "permission";
inline constexpr const char* kEventNativeCancelled = "native.cancelled";

// [{"cmd":int,"title":str,"enabled":bool,"checked":bool,"sep":bool}, ...]
std::string MenuItemsJson(const std::vector<MenuItem>& items);
std::string StringsJson(const std::vector<std::string>& items);
// menu{kind:"context",id,x,y,items}: x/y = the click in pane points (top-left).
NativeArgs ContextMenuEvent(uint64_t id, int x, int y, const std::vector<MenuItem>& items);
// menu{kind:"select",id,x,y,w,h[,font][,selected],items}: the <select>'s rect in pane points; font only when > 0,
// selected only when it names an item.
NativeArgs SelectMenuEvent(uint64_t id, NativeRect pane, double font_size, int selected, const std::vector<MenuItem>& items);
// file{id,mode[,title][,default],exts}: title clipped, default = DefaultFileName(default_name) (a path's last component
// only; save mode only, omitted when empty), exts bare extensions.
NativeArgs FileEvent(uint64_t id, FileMode mode, const std::string& title, const std::string& default_name,
                     const std::vector<std::string>& exts);
// permission{id,origin,kinds}: origin clipped like event URLs.
NativeArgs PermissionEvent(uint64_t id, const std::string& origin, const std::vector<std::string>& kinds);
NativeArgs CancelledEvent(uint64_t id);

// One `answer` op's args for a request of `kind`: exactly `id` + the kind's field, else nullopt (invalidRequest).
// Menu `index`: -1 (dismissed) or 0...item_count-1, plain decimal. File `paths`: JSON string array, each absolute,
// <= kMaxFilePath bytes, no NUL; at most one unless Multiple (<= kMaxFilePaths); [] = cancelled. Permission `allow`:
// "true"|"false".
struct NativeAnswer {
  int64_t index = -1;
  std::vector<std::string> paths;
  bool allow = false;
  bool dismiss = false;  // {id, dismiss:"true"}, any kind: the policy refusal (menu/chooser cancel, permission DISMISS)
};
std::optional<NativeAnswer> ParseNativeAnswer(NativeKind kind, FileMode mode, size_t item_count, const NativeArgs& args);
// `id`: 1...INT64_MAX, plain decimal (no sign, no leading zero).
std::optional<uint64_t> NativeIdArg(const NativeArgs& args);
// `viewer` op: exactly {attached: "true"|"false"}.
std::optional<bool> ViewerArg(const NativeArgs& args);

}  // namespace pbh
