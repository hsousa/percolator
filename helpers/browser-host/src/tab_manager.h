// Seam between the host shell (main.mm, socket_server.mm) and the tabs (#322); tab.mm implements it. Pure C++
// header: no CEF/AppKit, so the shell stays independent of what a tab is.
#pragma once

#include <cstddef>
#include <functional>
#include <map>
#include <memory>
#include <string>

#include "protocol.h"

namespace pbh {

using StringMap = std::map<std::string, std::string>;

// Error codes on the wire (reply `code`).
inline constexpr const char* kCodeUnknownOp = "unknownOp";
inline constexpr const char* kCodeUnknownTab = "unknownTab";
inline constexpr const char* kCodeInvalidRequest = "invalidRequest";  // missing/ill-typed tab or args
inline constexpr const char* kCodeBlocked = "blocked";                // message = VerdictReason
inline constexpr const char* kCodeTabExists = "tabExists";          // tab.create with a live id
inline constexpr const char* kCodeTabLimit = "tabLimit";            // tab.create past kMaxTabs
inline constexpr const char* kCodeShuttingDown = "shuttingDown";      // request after quit began
inline constexpr const char* kCodeBusy = "busy";                      // a wait queue is full (kMaxQueuedOps)

// Requests waiting for the CEF context (host) or for a tab's browser (OnAfterCreated): at most this many each, then
// kCodeBusy.
inline constexpr size_t kMaxQueuedOps = 256;

// Host -> daemon events. Thread-safe; dropped when no owner is attached.
class EventSink {
 public:
  virtual ~EventSink() = default;
  // false: the per-tab rate limit dropped it (event_limiter.h; reported as events.dropped). true: sent, or held by a
  // coalescing rule. A request event (#344 menu/file/permission) the limit dropped is answered by policy by its tab.
  virtual bool Emit(const std::string& event, const std::string& tab, const StringMap& data) = 0;
};

struct OpReply {
  bool ok = true;
  std::string code, message;
  StringMap result;
  static OpReply Ok(StringMap result = {}) { return {true, "", "", std::move(result)}; }
  static OpReply Error(std::string code, std::string message) {
    return {false, std::move(code), std::move(message), {}};
  }
};

// Call exactly once, from any thread (the reply is formatted and queued on the socket thread).
using ReplyFn = std::function<void(const OpReply&)>;

// Every op the tab manager owns: tab.create, tab.destroy, nav, back, forward, reload, geometry, input, zoom,
// screencast, cdp, viewer, answer (#344). `hello` is the shell's; anything else is unknownOp.
bool IsTabOp(const std::string& op);

class TabManager {
 public:
  virtual ~TabManager() = default;
  // UI thread, only after the CEF context is initialised (the shell queues earlier requests). req.op is a tab op.
  // Contract: tab.create with an id that exists -> kCodeTabExists; any other op naming a tab that does not exist (or no
  // tab) -> kCodeUnknownTab; policy refusal of a URL -> kCodeBlocked with VerdictReason.
  virtual void Handle(const Request& req, ReplyFn reply) = 0;
  // UI thread, once, when the host quits: close every browser. The shell waits until BrowserRegistry has no live
  // browser (host_app.h), then flushes cookies and leaves the message loop.
  virtual void CloseAll() = 0;
  // UI thread: counters for the `stats` op (tabs, closing, devtools, screencasts: live objects).
  virtual StringMap Stats() = 0;
};

// Host-side cap (the daemon enforces its own, lower, limit): tab.create past it (live + still closing tabs) ->
// kCodeTabLimit.
inline constexpr size_t kMaxTabs = 16;
inline bool TabLimitReached(size_t live, size_t closing) { return live + closing >= kMaxTabs; }

// tab.mm. `sink` must outlive the manager. Main thread; one per process.
// native_timeout: seconds an unanswered native UI request lives (#344, HostArgs::native_timeout).
std::unique_ptr<TabManager> MakeTabManager(EventSink* sink, double native_timeout);

}  // namespace pbh
