// One page's shared DevTools session split between the inspector frontend (#415) and the host/agent side (ADR 0003).
// Pure C++20 (std only); unit tested by tests/inspector_tests.cc. cdp.mm owns one router per PBHDevTools.
//
// Invariants (fail closed: the agent's `cdp{m}` never sees what only the inspector asked for):
// - Replies route by message id: an inspector call is sent under a host-wide id (the caller's allocator) and its reply
//   goes back to the frontend under the frontend's own id. Any other reply is the host's.
// - Events route by the domains each side enabled. Inspector side: any `D.*` call but `D.disable` (implicit enablers
//   such as DOM.getDocument or Storage.track* count). Host/agent side: `D.enable`, plus DOM.getDocument,
//   DOM.getFlattenedDocument (Chromium enables DOM on them) and Input.setInterceptDrags (Input.dragIntercepted). An
//   event goes to every side that has its domain; none = dropped. Events carrying a sessionId (child targets: only the
//   inspector attaches) go to the inspector only. Page.screencastFrame / Page.screencastVisibilityChanged go to the
//   host only (its cast), as does Runtime.bindingCalled of the section's binding (#1707, section_click.h), which needs
//   no enable.
// - A `D.disable` from one side while the other still has D is swallowed: never sent, answered `{}`.
// - Inspector calls the host reserves are answered -32601, never sent: Page.startScreencast / stopScreencast /
//   screencastFrameAck (the host's cast), Page.close and Browser.close / crash / crashGpuProcess (the host owns the
//   page and is shared), Browser.grantPermissions / resetPermissions / setPermission / setDownloadBehavior and
//   Page.setDownloadBehavior (the host's permission and download policy), Target.attachToBrowserTarget /
//   attachToTarget / createTarget / closeTarget / exposeDevToolsProtocol / createBrowserContext / disposeBrowserContext
//   (the inspector reaches its own page and the children auto-attach gives it, never the browser target, another tab,
//   or a target the host does not own).
// - A message that does not scan (not one JSON object, an escaped top-level key, duplicate id/method/sessionId,
//   non-integer id) is dropped in both directions. An inspector reply arriving after CloseInspector is the host's.
// - Host calls are two-phase: WouldSwallowHost before sending, then HostSent once it went out (HostSwallowed when
//   swallowed), so a call that could not be sent never changes the host's domains. An inspector call that could not be
//   sent: InspectorSendFailed (its slot freed, the frontend answered -32000).
// - CloseInspector: inspector state is reset first, then the caller sends the returned calls as host, in order:
//   Debugger.disable (resumes a pause), Target.detachFromTarget for every child session the inspector attached (a
//   paused worker / OOPIF resumes on detach), `D.disable` for every other inspector-only domain, a reset for every
//   Emulation override the inspector set (the host side's last call of that method again when it made one, e.g. the
//   person's appearance), Target.setAutoAttach/setDiscoverTargets off when Target was used. Domains the host side still
//   has are left as they are (Page: scripts the frontend added with Page.addScriptToEvaluateOnNewDocument stay until
//   the next navigation of a new document context; the frontend adds none in hosted mode). Replies are the host's.
#pragma once

#include <cstddef>
#include <cstdint>
#include <map>
#include <optional>
#include <set>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace pbh {

// Top-level fields of one DevTools message. id_begin/id_end: the byte range of the id's number token;
// params_begin/params_end: the raw `params` value (both 0 when absent).
struct DevToolsFields {
  bool has_id = false;
  int64_t id = 0;
  size_t id_begin = 0, id_end = 0;
  size_t params_begin = 0, params_end = 0;
  std::string method;   // "" = absent
  std::string session;  // "" = absent
};

// nullopt: not exactly one JSON object (whitespace around allowed), a top-level key with an escape, id/method/sessionId
// duplicated or of the wrong type (id an integer in int64 range, method/sessionId strings without escapes), nesting
// past 512. Other values are skipped (strings found by their closing quote, numbers, literals, nested containers)
// without decoding or validating their contents.
std::optional<DevToolsFields> ScanDevToolsMessage(std::string_view json);

// A string member `key` of one JSON object (top level of `object`), without escapes; nullopt when absent, of another
// type, escaped, or `object` is not an object.
std::optional<std::string> ObjectStringField(std::string_view object, std::string_view key);

// `json` with its top-level id token (f.id_begin...f.id_end) replaced by `id`.
std::string ReplaceMessageId(std::string_view json, const DevToolsFields& f, int64_t id);

// Text before the first '.', "" when there is none.
std::string_view DomainOf(std::string_view method);

struct RouterStats {
  uint64_t from_inspector = 0;  // frontend messages sent to the page
  uint64_t to_inspector = 0;    // replies + events sent to the frontend
  uint64_t swallowed = 0;       // disables answered locally (either side)
  uint64_t refused = 0;         // reserved inspector calls + inspector calls past kMaxInflight
  uint64_t dropped = 0;         // unscannable messages, events nobody enabled
  std::map<std::string, uint64_t> inspector_domains;  // deliveries to the frontend by domain (replies: the call's)
};

class DevToolsRouter {
 public:
  // Inspector calls awaiting their reply; past it the frontend gets -32000 "too many calls in flight".
  static constexpr size_t kMaxInflight = 4096;

  struct Outbound {
    enum class Kind { Send, Reply, Drop };
    Kind kind = Kind::Drop;
    std::string message;  // Send: to SendDevToolsMessage; Reply: to the frontend
  };
  struct Inbound {
    bool to_host = false;                  // let CEF parse it for the host (results, agent/screencast events)
    std::optional<std::string> to_inspector;  // the message for the frontend
  };

  bool inspector_open() const { return open_; }
  void OpenInspector();
  // A frontend message. host_id: a fresh host-wide id, used when the call is sent.
  Outbound FromInspector(std::string_view raw, int64_t host_id);
  // The Send of host_id did not go out: its slot is freed; the frontend's -32000 reply (nullopt: unknown id).
  std::optional<std::string> InspectorSendFailed(int64_t host_id);

  // Host/agent calls (top level; child sessions are never the host's).
  bool WouldSwallowHost(std::string_view method) const;
  // The call went out. params: its raw params JSON (kept for Emulation.* only).
  void HostSent(std::string_view method, std::string_view params = "{}");
  void HostSwallowed(std::string_view method);
  // Tests / callers that send unconditionally: WouldSwallowHost, then HostSwallowed (false) or HostSent (true).
  bool FromHost(std::string_view method, std::string_view params = "{}");

  // A page message (result or event).
  Inbound FromPage(std::string_view raw);
  // (method, params JSON) calls to send as host; nothing when the inspector was not open.
  std::vector<std::pair<std::string, std::string>> CloseInspector();

  const RouterStats& stats() const { return stats_; }
  bool HostHas(std::string_view domain) const { return host_.count(std::string(domain)) > 0; }
  bool InspectorHas(std::string_view domain) const { return inspector_.count(std::string(domain)) > 0; }
  size_t inflight() const { return inflight_.size(); }
  size_t children() const { return children_.size(); }

 private:
  struct Call {
    int64_t frontend_id;
    std::string domain;
  };
  bool open_ = false;
  std::set<std::string> host_, inspector_;
  std::map<int64_t, Call> inflight_;               // host id -> frontend call
  std::set<std::string> children_;                 // child sessions attached while the inspector was open
  std::set<std::string> inspector_emulation_;      // Emulation.* methods the inspector called (top level)
  std::map<std::string, std::string> host_emulation_;  // the host side's last params per Emulation.* method
  RouterStats stats_;
};

}  // namespace pbh
