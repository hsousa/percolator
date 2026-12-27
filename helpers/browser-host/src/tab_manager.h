// Seam between the host shell (main.mm, socket_server.mm) and the tabs (#322); tab.mm implements it. Pure C++
// header: no CEF/AppKit, so the shell stays independent of what a tab is.
#pragma once

#include <cstddef>
#include <functional>
#include <map>
#include <memory>
#include <string>

#include "media_channel.h"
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

inline constexpr const char* kCodeSuperseded = "superseded";          // a hover `element` a newer one replaced (#1643)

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

// Media records out (#317): main.mm adapts SocketServer::SendMedia/ForgetMediaSid. Any thread.
class MediaSink {
 public:
  virtual ~MediaSink() = default;
  // Lost: the sid's backlog crossed kMediaLostAt (its frames drop until a keyframe): the session is asked for one.
  enum class Result { Queued, Dropped, Lost, NoChannel };
  virtual Result Send(const std::string& sid, std::string record, bool keyframe) = 0;
  // A stopped session: its accounting and unsent records go (never called for a sid that may still send).
  virtual void Forget(const std::string& sid) = 0;
};

// Payloads of an ended record (flags kMediaEnded): why the host ended a session on its own.
inline constexpr const char* kMediaEndedTabClosed = "tabClosed";  // tab destroyed, closed, renderer crashed, quit
// kMaxEncoderStartFailures consecutive failed encoder starts (VTCompressionSessionCreate): the session ends.
inline constexpr const char* kMediaEndedEncoderFailed = "encoderFailed";
// Other ended payloads are op codes: invalidRequest (retired sid, sid table full, session caps, queue full), unknownTab.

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
// screencast, cdp, viewer, answer (#344), remoteinput, site.clear, appearance, inspector.open, inspector.close (#415), element,
// capture (#1643).
// `hello` is the shell's; anything else is unknownOp.
bool IsTabOp(const std::string& op);
// Ops an inspector surface id (`<tab>#inspector`, inspector_secret.h) may name: geometry, input, viewer, remoteinput.
// Any other op on a surface id -> kCodeInvalidRequest.
bool IsInspectorSurfaceOp(const std::string& op);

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
  // UI thread: counters for the `stats` op (tabs, closing, devtools, screencasts, media_sessions: live objects).
  virtual StringMap Stats() = 0;
  // UI thread (#317): one parsed media control line (ParseMediaControl). Any time (tabs exist only after the CEF
  // context). encode: unknown tab -> ended record `unknownTab`; tab not ready -> queued (kMaxQueuedOps, then ended
  // `invalidRequest`); a retired sid (stopped/ended on this connection) -> ended `invalidRequest`; a live sid ->
  // replaced. Other ops naming no live session: logged, ignored.
  virtual void HandleMedia(const MediaControl& c) = 0;
  // UI thread: the media connection is gone; every session ends (casts stop when none is left), sids start over.
  virtual void MediaLost() = 0;
};

// Host-side cap (the daemon enforces its own, lower, limit): tab.create past it (live + still closing tabs) ->
// kCodeTabLimit.
inline constexpr size_t kMaxTabs = 16;
inline bool TabLimitReached(size_t live, size_t closing) { return live + closing >= kMaxTabs; }

// tab.mm. `sink` must outlive the manager. Main thread; one per process.
// native_timeout: seconds an unanswered native UI request lives (#344, HostArgs::native_timeout). media: borrowed,
// outlives the manager (#317).
std::unique_ptr<TabManager> MakeTabManager(EventSink* sink, double native_timeout, MediaSink* media);

}  // namespace pbh
