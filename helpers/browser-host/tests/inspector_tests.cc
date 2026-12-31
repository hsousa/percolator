// Inspector bridge pure units (#415): devtools_router.h (scan, id rewrite, routing table), ws_codec.h (SHA-1, base64,
// handshake, frames), inspector_secret.h (surface ids, secrets, accept once), page_rules.h InspectorNavVerdict, tab op
// list.
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "../src/devtools_router.h"
#include "../src/inspector_secret.h"
#include "../src/page_rules.h"
#include "../src/policy.h"
#include "../src/tab_manager.h"
#include "../src/ws_codec.h"
#include "test_main.h"

using pbh::DevToolsRouter;
using Kind = pbh::DevToolsRouter::Outbound::Kind;

namespace {

std::string Hex(std::string_view raw) {
  static const char* d = "0123456789abcdef";
  std::string s;
  for (char ch : raw) {
    unsigned char c = static_cast<unsigned char>(ch);
    s += d[c >> 4];
    s += d[c & 15];
  }
  return s;
}

void TestScan() {
  auto f = pbh::ScanDevToolsMessage(R"({"id":12,"method":"DOM.enable","params":{"a":[1,{"id":3}],"s":"x\"}"}})");
  CHECK(f && f->has_id && f->id == 12 && f->method == "DOM.enable" && f->session.empty());
  auto e = pbh::ScanDevToolsMessage(R"( {"method":"Network.requestWillBeSent","params":{},"sessionId":"AB12"} )");
  CHECK(e && !e->has_id && e->method == "Network.requestWillBeSent" && e->session == "AB12");
  auto r = pbh::ScanDevToolsMessage(R"({"id":-7,"result":{"nodes":[true,false,null,1.5e3]}})");
  CHECK(r && r->has_id && r->id == -7 && r->method.empty());
  // Rewrite keeps everything else byte for byte.
  std::string msg = R"({"method":"X.y","id":  5 ,"params":{}})";
  auto m = pbh::ScanDevToolsMessage(msg);
  CHECK(m && pbh::ReplaceMessageId(msg, *m, 90001) == R"({"method":"X.y","id":  90001 ,"params":{}})");
  for (const char* bad : {
           "", "[]", "{", "{}x", R"({"id":1,"id":2})", R"({"method":"a","method":"b"})", "{\"\\" "u0069d\":1}",
           R"({"id":1.5})", R"({"id":"1"})", R"({"id":1e2})", R"({"id":99999999999999999999})", R"({"method":7})",
           "{\"method\":\"A.\\" "u0062\"}", R"({"sessionId":null})", R"({"id":1,})", R"({"id":1 "x":2})", R"({"a":[1,}})",
           R"({"a":"unterminated})", R"({"a":{"b":[}]}})", "{\"\x01\":1}", R"({"id":01})", R"({"id":-})"}) {
    CHECK_CTX(!pbh::ScanDevToolsMessage(bad), bad);
  }
  CHECK(pbh::ScanDevToolsMessage(R"({})"));  // a valid object with none of the fields (callers drop it)
  CHECK(pbh::DomainOf("Network.enable") == "Network");
  CHECK(pbh::DomainOf("nodot").empty());
}

uint64_t Delivered(const DevToolsRouter& r, const char* domain) {
  auto it = r.stats().inspector_domains.find(domain);
  return it == r.stats().inspector_domains.end() ? 0 : it->second;
}

std::string Frontend(int64_t id, const std::string& method, const std::string& extra = "") {
  return "{\"id\":" + std::to_string(id) + ",\"method\":\"" + method + "\"" + extra + "}";
}

void TestRouterReplies() {
  DevToolsRouter r;
  r.OpenInspector();
  auto out = r.FromInspector(Frontend(1, "Runtime.evaluate", R"(,"params":{"expression":"1"})"), 501);
  CHECK(out.kind == Kind::Send && out.message == R"({"id":501,"method":"Runtime.evaluate","params":{"expression":"1"}})");
  CHECK(r.inflight() == 1);
  // The reply under the host id goes back to the frontend under its own id, never to the host.
  auto in = r.FromPage(R"({"id":501,"result":{"result":{"type":"number","value":1}}})");
  CHECK(!in.to_host && in.to_inspector == std::optional<std::string>(R"({"id":1,"result":{"result":{"type":"number","value":1}}})"));
  CHECK(r.inflight() == 0 && Delivered(r, "Runtime") == 1);
  // A reply nobody of the inspector waits for (host calls, or an inspector reply already delivered) is the host's.
  auto host = r.FromPage(R"({"id":501,"result":{}})");
  CHECK(host.to_host && !host.to_inspector);
  auto err = r.FromInspector(Frontend(2, "DOM.getDocument"), 502);
  CHECK(err.kind == Kind::Send);
  auto e = r.FromPage(R"({"id":502,"error":{"code":-32000,"message":"x"}})");
  CHECK(!e.to_host && e.to_inspector == std::optional<std::string>(R"({"id":2,"error":{"code":-32000,"message":"x"}})"));
  // Frontend junk is dropped, never sent.
  for (const char* bad : {"nope", R"({"method":"A.b"})", R"({"id":3})", R"({"id":3,"method":""})"}) {
    CHECK_CTX(r.FromInspector(bad, 600).kind == Kind::Drop, bad);
  }
  // Reserved calls answered -32601 with the frontend's id, never sent.
  for (const char* m : {"Page.startScreencast", "Page.stopScreencast", "Page.screencastFrameAck", "Browser.close",
                        "Browser.crash", "Browser.crashGpuProcess", "Target.attachToBrowserTarget",
                        "Target.attachToTarget", "Target.createTarget", "Target.closeTarget",
                        "Target.exposeDevToolsProtocol", "Target.createBrowserContext", "Target.disposeBrowserContext",
                        "Page.close", "Browser.grantPermissions", "Browser.resetPermissions", "Browser.setPermission",
                        "Browser.setDownloadBehavior", "Page.setDownloadBehavior"}) {
    auto x = r.FromInspector(Frontend(9, m), 700);
    CHECK_CTX(x.kind == Kind::Reply && x.message.find("\"id\":9") != std::string::npos &&
                  x.message.find("-32601") != std::string::npos,
              m);
  }
  CHECK(r.inflight() == 0);
  // Reserved in a child session too; the auto-attach call the frontend makes is not reserved.
  CHECK(r.FromInspector(Frontend(11, "Target.attachToBrowserTarget", R"(,"sessionId":"S1")"), 701).kind == Kind::Reply);
  CHECK(r.FromInspector(Frontend(12, "Target.setAutoAttach"), 702).kind == Kind::Send);
  CHECK(r.FromPage(R"({"id":702,"result":{}})").to_inspector);
  // Child-session calls are sent (with the session) and answered back by id too.
  auto child = r.FromInspector(Frontend(10, "Profiler.enable", R"(,"sessionId":"S1")"), 800);
  CHECK(child.kind == Kind::Send && child.message.find("\"id\":800") != std::string::npos &&
        child.message.find("\"sessionId\":\"S1\"") != std::string::npos);
  auto cr = r.FromPage(R"({"id":800,"result":{},"sessionId":"S1"})");
  CHECK(!cr.to_host && cr.to_inspector && cr.to_inspector->find("\"id\":10") != std::string::npos);
  // Child-session enables are not the page's: the top-level domain is not the inspector's because of them.
  CHECK(!r.InspectorHas("Profiler"));
}

void TestRouterInflightCap() {
  DevToolsRouter r;
  r.OpenInspector();
  for (size_t i = 0; i < DevToolsRouter::kMaxInflight; i++) {
    CHECK(r.FromInspector(Frontend(static_cast<int64_t>(i), "DOM.getDocument"), static_cast<int64_t>(10000 + i)).kind == Kind::Send);
  }
  auto over = r.FromInspector(Frontend(99999, "DOM.getDocument"), 1);
  CHECK(over.kind == Kind::Reply && over.message.find("\"id\":99999") != std::string::npos &&
        over.message.find("-32000") != std::string::npos);
  CHECK(r.stats().refused == 1);
}

void TestRouterEvents() {
  DevToolsRouter r;
  // Host side: Page from the host's own Page.enable; DOM implicitly through getDocument.
  CHECK(r.FromHost("Page.enable"));
  CHECK(r.FromHost("DOM.getDocument"));
  CHECK(r.HostHas("Page") && r.HostHas("DOM") && !r.HostHas("Runtime"));
  CHECK(r.FromHost("Runtime.evaluate") && !r.HostHas("Runtime"));  // not an enabler
  // No inspector: domains nobody enabled are dropped (fail closed), the host's go to the host.
  auto page = r.FromPage(R"({"method":"Page.loadEventFired","params":{}})");
  CHECK(page.to_host && !page.to_inspector);
  auto net = r.FromPage(R"({"method":"Network.requestWillBeSent","params":{}})");
  CHECK(!net.to_host && !net.to_inspector);
  auto insp = r.FromPage(R"({"method":"Inspector.targetCrashed","params":{}})");
  CHECK(!insp.to_host && !insp.to_inspector);
  CHECK(!r.FromPage("garbage").to_host);

  r.OpenInspector();
  for (const char* m : {"Network.enable", "Debugger.enable", "DOM.enable", "Storage.trackCacheStorageForOrigin",
                        "Target.setAutoAttach", "Page.enable"}) {
    CHECK_CTX(r.FromInspector(Frontend(1, m), 900).kind == Kind::Send, m);
  }
  CHECK(r.InspectorHas("Network") && r.InspectorHas("Storage") && r.InspectorHas("Target") && !r.HostHas("Network"));
  // Inspector-only domain: to the frontend only (the agent's cdp{m} never sees it).
  auto n = r.FromPage(R"({"method":"Network.requestWillBeSent","params":{"requestId":"1"}})");
  CHECK(!n.to_host && n.to_inspector == std::optional<std::string>(R"({"method":"Network.requestWillBeSent","params":{"requestId":"1"}})"));
  auto d = r.FromPage(R"({"method":"Debugger.paused","params":{}})");
  CHECK(!d.to_host && d.to_inspector);
  // Shared domain: both.
  auto dom = r.FromPage(R"({"method":"DOM.documentUpdated","params":{}})");
  CHECK(dom.to_host && dom.to_inspector);
  // Host-only: the cast, even though the inspector has Page.
  auto frame = r.FromPage(R"({"method":"Page.screencastFrame","params":{"sessionId":1}})");
  CHECK(frame.to_host && !frame.to_inspector);
  auto vis = r.FromPage(R"({"method":"Page.screencastVisibilityChanged","params":{}})");
  CHECK(vis.to_host && !vis.to_inspector);
  // Child sessions: the inspector's only.
  auto child = r.FromPage(R"({"method":"Page.loadEventFired","params":{},"sessionId":"S"})");
  CHECK(!child.to_host && child.to_inspector);
  // Nobody's domain.
  auto css = r.FromPage(R"({"method":"CSS.styleSheetAdded","params":{}})");
  CHECK(!css.to_host && !css.to_inspector);
  CHECK(Delivered(r, "Network") == 1);
}

void TestRouterDisables() {
  DevToolsRouter r;
  r.FromHost("Page.enable");
  r.FromHost("DOM.enable");
  r.OpenInspector();
  r.FromInspector(Frontend(1, "DOM.enable"), 100);
  r.FromInspector(Frontend(2, "Network.enable"), 101);
  // Inspector disables a domain the host still has: swallowed, answered {} with its id.
  auto pd = r.FromInspector(Frontend(3, "Page.disable"), 102);
  CHECK(pd.kind == Kind::Reply && pd.message == R"({"id":3,"result":{}})");
  CHECK(r.HostHas("Page"));
  // Agent disables DOM while the inspector has it: swallowed; host side no longer gets DOM events.
  CHECK(!r.FromHost("DOM.disable"));
  CHECK(!r.HostHas("DOM") && r.InspectorHas("DOM"));
  auto dom = r.FromPage(R"({"method":"DOM.documentUpdated","params":{}})");
  CHECK(!dom.to_host && dom.to_inspector);
  // Inspector disables its own Network: sent.
  CHECK(r.FromInspector(Frontend(4, "Network.disable"), 103).kind == Kind::Send);
  CHECK(!r.InspectorHas("Network"));
  // Host disables a domain only it has: sent.
  CHECK(r.FromHost("Log.enable") && r.FromHost("Log.disable") && !r.HostHas("Log"));
  // Inspector disables DOM now nobody else has: sent.
  CHECK(r.FromInspector(Frontend(5, "DOM.disable"), 104).kind == Kind::Send);
  CHECK(r.stats().swallowed == 2);
  // A child-session disable is never swallowed.
  CHECK(r.FromInspector(Frontend(6, "Page.disable", R"(,"sessionId":"S")"), 105).kind == Kind::Send);
}

void TestRouterClose() {
  DevToolsRouter none;
  CHECK(none.CloseInspector().empty());
  DevToolsRouter r;
  r.FromHost("Page.enable");
  r.FromHost("DOM.getDocument");
  r.OpenInspector();
  for (const char* m : {"Network.enable", "Debugger.enable", "Overlay.setInspectMode", "DOM.enable", "Page.enable",
                        "Target.setAutoAttach", "Emulation.setDeviceMetricsOverride", "Storage.trackIndexedDBForOrigin",
                        "Runtime.enable"}) {
    r.FromInspector(Frontend(1, m), 200);
  }
  auto plan = r.CloseInspector();
  std::vector<std::string> methods;
  for (auto& [m, p] : plan) methods.push_back(m);
  // Debugger first (resumes a pause); no disable for domains the host keeps or that have none.
  CHECK(!methods.empty() && methods[0] == "Debugger.disable");
  auto has = [&](const char* m) {
    for (auto& x : methods) if (x == m) return true;
    return false;
  };
  CHECK(has("Network.disable") && has("Overlay.disable") && has("Runtime.disable"));
  CHECK(!has("DOM.disable") && !has("Page.disable") && !has("Emulation.disable") && !has("Storage.disable") &&
        !has("Target.disable"));
  bool auto_attach_off = false, discover_off = false;
  for (auto& [m, p] : plan) {
    if (m == "Target.setAutoAttach") auto_attach_off = p == R"({"autoAttach":false,"waitForDebuggerOnStart":false,"flatten":true})";
    if (m == "Target.setDiscoverTargets") discover_off = p == R"({"discover":false})";
  }
  CHECK(auto_attach_off && discover_off);
  // State reset first: the plan's disables are not swallowed, the host keeps its domains, nothing goes to a frontend.
  CHECK(!r.inspector_open() && !r.InspectorHas("Network"));
  CHECK(r.FromHost("Network.disable"));
  CHECK(r.HostHas("Page") && r.HostHas("DOM"));
  auto late = r.FromPage(R"({"id":200,"result":{}})");
  CHECK(late.to_host && !late.to_inspector);
  auto ev = r.FromPage(R"({"method":"Network.dataReceived","params":{}})");
  CHECK(!ev.to_host && !ev.to_inspector);
  // Reopen starts clean.
  r.OpenInspector();
  CHECK(r.inspector_open() && !r.InspectorHas("Debugger") && r.inflight() == 0);
  CHECK(r.FromInspector(Frontend(1, "Inspector.enable"), 300).kind == Kind::Send);
  auto plan2 = r.CloseInspector();
  CHECK(plan2.size() == 1 && plan2[0].first == "Inspector.disable");
}

// Review fixes: escapes in skipped values, params range, ObjectStringField.
void TestScanValues() {
  auto a = pbh::ScanDevToolsMessage("{\"a\":\"x\\\\\",\"id\":4}");  // value ends in an escaped backslash
  CHECK(a && a->id == 4);
  auto b = pbh::ScanDevToolsMessage("{\"a\":\"q\\\"}\\\\\\\"\",\"id\":5}");  // escaped quotes inside
  CHECK(b && b->id == 5);
  std::string m = R"({"method":"Target.attachedToTarget","params":{"sessionId":"C1","targetInfo":{"sessionId":"no"}}})";
  auto f = pbh::ScanDevToolsMessage(m);
  CHECK(f && f->params_end > f->params_begin);
  std::string_view params = std::string_view(m).substr(f->params_begin, f->params_end - f->params_begin);
  CHECK(params.front() == '{' && params.back() == '}');
  CHECK(pbh::ObjectStringField(params, "sessionId") == std::optional<std::string>("C1"));
  CHECK(!pbh::ObjectStringField(params, "missing"));
  CHECK(!pbh::ObjectStringField(R"({"sessionId":3})", "sessionId"));
  CHECK(!pbh::ObjectStringField("{\"sessionId\":\"a\\nb\"}", "sessionId"));
  CHECK(!pbh::ObjectStringField("[1]", "sessionId"));
  auto none = pbh::ScanDevToolsMessage(R"({"id":1})");
  CHECK(none && none->params_begin == 0 && none->params_end == 0);
}

void TestRouterHostTwoPhase() {
  DevToolsRouter r;
  r.HostSent("DOM.enable");
  r.OpenInspector();
  r.FromInspector(Frontend(1, "DOM.enable"), 10);
  r.FromPage(R"({"id":10,"result":{}})");
  // Would swallow, but nothing changes until the caller commits.
  CHECK(r.WouldSwallowHost("DOM.disable") && r.HostHas("DOM"));
  r.HostSwallowed("DOM.disable");
  CHECK(!r.HostHas("DOM") && r.stats().swallowed == 1);
  CHECK(!r.WouldSwallowHost("Log.enable"));
  // A call that never went out (serialization failed) leaves the host's domains alone.
  CHECK(!r.WouldSwallowHost("Accessibility.enable") && !r.HostHas("Accessibility"));
  // Input.setInterceptDrags opts the host side into Input events.
  r.HostSent("Input.setInterceptDrags", R"({"enabled":true})");
  auto drag = r.FromPage(R"({"method":"Input.dragIntercepted","params":{}})");
  CHECK(drag.to_host && !drag.to_inspector);
  // An inspector call that could not be sent: slot freed, the frontend answered with its own id.
  CHECK(r.FromInspector(Frontend(7, "Profiler.enable"), 900).kind == Kind::Send && r.inflight() == 1);
  auto failed = r.InspectorSendFailed(900);
  CHECK(failed && failed->find("\"id\":7") != std::string::npos && failed->find("-32000") != std::string::npos);
  CHECK(r.inflight() == 0 && !r.InspectorSendFailed(900));
}

void TestRouterCloseRestores() {
  DevToolsRouter r;
  r.HostSent("Page.enable");
  const char* appearance = R"({"features":[{"name":"prefers-color-scheme","value":"dark"}]})";
  r.HostSent("Emulation.setEmulatedMedia", appearance);
  r.OpenInspector();
  for (const char* m : {"Emulation.setDeviceMetricsOverride", "Emulation.setEmulatedMedia",
                        "Emulation.setScriptExecutionDisabled", "Emulation.setHardwareConcurrencyOverride",
                        "Target.setAutoAttach", "Debugger.enable"}) {
    r.FromInspector(Frontend(1, m), 100);
  }
  // A child-session Emulation call is the child's (detached on close), not the page's.
  r.FromInspector(Frontend(2, "Emulation.setCPUThrottlingRate", R"(,"sessionId":"C1")"), 101);
  r.FromPage(R"({"method":"Target.attachedToTarget","params":{"sessionId":"C1","targetInfo":{"type":"iframe"}}})");
  r.FromPage(R"({"method":"Target.attachedToTarget","params":{"sessionId":"C2","targetInfo":{"type":"worker"}}})");
  r.FromPage(R"({"method":"Target.detachedFromTarget","params":{"sessionId":"C2"}})");
  CHECK(r.children() == 1);
  auto plan = r.CloseInspector();
  auto at = [&](const std::string& m, const std::string& p) -> int {
    for (size_t i = 0; i < plan.size(); i++) {
      if (plan[i].first == m && (p.empty() || plan[i].second == p)) return static_cast<int>(i);
    }
    return -1;
  };
  CHECK(at("Debugger.disable", "") == 0);
  CHECK(at("Target.detachFromTarget", R"({"sessionId":"C1"})") == 1);
  CHECK(at("Target.detachFromTarget", R"({"sessionId":"C2"})") < 0);
  CHECK(at("Emulation.clearDeviceMetricsOverride", "{}") > 0);
  CHECK(at("Emulation.setEmulatedMedia", appearance) > 0);  // the person's appearance again, not cleared
  CHECK(at("Emulation.setScriptExecutionDisabled", R"({"value":false})") > 0);
  CHECK(at("Emulation.setCPUThrottlingRate", "") < 0);  // only the child set it
  CHECK(at("Emulation.setHardwareConcurrencyOverride", "") < 0);  // no known reset: left alone
  CHECK(at("Target.setAutoAttach", "") > at("Target.detachFromTarget", ""));
  CHECK(r.children() == 0);
  // Without a host call of the method, setEmulatedMedia is cleared; children seen after close are not tracked.
  DevToolsRouter q;
  q.OpenInspector();
  q.FromInspector(Frontend(1, "Emulation.setEmulatedMedia"), 1);
  auto p2 = q.CloseInspector();
  CHECK(p2.size() == 1 && p2[0].first == "Emulation.setEmulatedMedia" && p2[0].second == R"({"media":"","features":[]})");
  q.FromPage(R"({"method":"Target.attachedToTarget","params":{"sessionId":"Z"}})");
  CHECK(q.children() == 0);
}

void TestSha1Base64() {
  CHECK(Hex(pbh::Sha1("")) == "da39a3ee5e6b4b0d3255bfef95601890afd80709");
  CHECK(Hex(pbh::Sha1("abc")) == "a9993e364706816aba3e25717850c26c9cd0d89d");
  CHECK(Hex(pbh::Sha1("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")) ==
        "84983e441c3bd26ebaae4aa1f95129e5e54670f1");
  CHECK(Hex(pbh::Sha1(std::string(1000000, 'a'))) == "34aa973cd4c4daa4f61eeb2bdbad27316534016f");
  CHECK(pbh::Base64("") == "" && pbh::Base64("f") == "Zg==" && pbh::Base64("fo") == "Zm8=" &&
        pbh::Base64("foo") == "Zm9v" && pbh::Base64("foobar") == "Zm9vYmFy");
  // RFC 6455 §1.3 example.
  CHECK(pbh::WebSocketAccept("dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=");
}

std::string Head(const std::string& target, const std::string& extra = "",
                 const std::string& key = "dGhlIHNhbXBsZSBub25jZQ==") {
  return "GET " + target + " HTTP/1.1\r\nHost: 127.0.0.1:5000\r\nUpgrade: websocket\r\nConnection: keep-alive, Upgrade\r\n"
         "Sec-WebSocket-Key: " + key + "\r\nSec-WebSocket-Version: 13\r\n" + extra + "\r\n";
}

void TestHandshake() {
  std::string ok = Head("/inspector/abc");
  CHECK(pbh::WsHeadEnd(ok) == ok.size());
  CHECK(pbh::WsHeadEnd(ok.substr(0, ok.size() - 1)) == std::string::npos);
  auto h = pbh::ParseWsHandshake(ok);
  CHECK(h && h->path == "/inspector/abc" && h->key == "dGhlIHNhbXBsZSBub25jZQ==");
  // Header names and the Upgrade value are case-insensitive.
  std::string lower = "GET /p HTTP/1.1\r\nupgrade: WebSocket\r\nconnection: upgrade\r\nsec-websocket-key: "
                      "dGhlIHNhbXBsZSBub25jZQ==\r\nsec-websocket-version: 13\r\n\r\n";
  CHECK(pbh::ParseWsHandshake(lower));
  std::string many;
  for (int i = 0; i < 65; i++) many += "X-" + std::to_string(i) + ": y\r\n";
  for (const std::string& bad : {
           std::string("POST /p HTTP/1.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: "
                       "dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"),
           std::string("GET /p HTTP/1.0\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: "
                       "dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"),
           std::string("GET /p HTTP/1.1\r\nConnection: Upgrade\r\nSec-WebSocket-Key: "
                       "dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"),
           Head("/p", "", "short=="), Head("/p", "", "dGhlIHNhbXBsZSBub25jZQ=x"),
           std::string("GET /p HTTP/1.1\r\nUpgrade: websocket\r\nConnection: close\r\nSec-WebSocket-Key: "
                       "dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"),
           std::string("GET /p HTTP/1.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: "
                       "dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 8\r\n\r\n"),
           Head("/p", many), std::string("GET  HTTP/1.1\r\n\r\n"), std::string("garbage\r\n\r\n"),
           Head("/p", "Bad header line\r\n")}) {
    CHECK_CTX(!pbh::ParseWsHandshake(bad), bad.c_str());
  }
  std::string resp = pbh::WsAcceptResponse("dGhlIHNhbXBsZSBub25jZQ==");
  CHECK(resp.rfind("HTTP/1.1 101 Switching Protocols\r\n", 0) == 0);
  CHECK(resp.find("Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n") != std::string::npos);
  CHECK(resp.size() >= 4 && resp.substr(resp.size() - 4) == "\r\n\r\n");
}

std::string ClientFrame(uint8_t first, std::string_view payload, bool masked = true, uint8_t len_override = 0) {
  std::string f;
  f += static_cast<char>(first);
  size_t n = payload.size();
  uint8_t mask_bit = masked ? 0x80 : 0;
  if (len_override) {
    f += static_cast<char>(mask_bit | len_override);
  } else if (n < 126) {
    f += static_cast<char>(mask_bit | n);
  } else if (n < 65536) {
    f += static_cast<char>(mask_bit | 126);
    f += static_cast<char>(n >> 8);
    f += static_cast<char>(n & 0xff);
  } else {
    f += static_cast<char>(mask_bit | 127);
    for (int i = 7; i >= 0; i--) f += static_cast<char>((static_cast<uint64_t>(n) >> (i * 8)) & 0xff);
  }
  const uint8_t key[4] = {0x37, 0xfa, 0x21, 0x3d};
  if (masked) f.append(reinterpret_cast<const char*>(key), 4);
  for (size_t i = 0; i < n; i++) {
    f += static_cast<char>(static_cast<uint8_t>(payload[i]) ^ (masked ? key[i % 4] : 0));
  }
  return f;
}

void TestFrames() {
  // RFC 6455 §5.7 masked "Hello".
  pbh::WsDecoder d;
  std::vector<pbh::WsDecoder::Message> out;
  const unsigned char hello[] = {0x81, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58};
  CHECK(d.Feed(std::string_view(reinterpret_cast<const char*>(hello), sizeof hello), &out));
  CHECK(out.size() == 1 && out[0].op == pbh::WsOpcode::Text && out[0].payload == "Hello");
  // Byte at a time, fragments, 16- and 64-bit lengths, a ping between fragments.
  out.clear();
  std::string big(70000, 'z');
  std::string stream = ClientFrame(0x01, "He") + ClientFrame(0x89, "p") + ClientFrame(0x80, "llo") +
                       ClientFrame(0x81, std::string(300, 'y')) + ClientFrame(0x81, big) + ClientFrame(0x8A, "") +
                       ClientFrame(0x88, "\x03\xe8");
  pbh::WsDecoder slow;
  for (char c : stream) CHECK(slow.Feed(std::string_view(&c, 1), &out));
  CHECK(out.size() == 6);
  CHECK(out[0].op == pbh::WsOpcode::Ping && out[0].payload == "p");
  CHECK(out[1].op == pbh::WsOpcode::Text && out[1].payload == "Hello");
  CHECK(out[2].payload == std::string(300, 'y') && out[3].payload == big);
  CHECK(out[4].op == pbh::WsOpcode::Pong && out[5].op == pbh::WsOpcode::Close);
  // Errors stop the decoder for good.
  for (const std::string& bad : {ClientFrame(0x81, "x", false), ClientFrame(0xC1, "x"), ClientFrame(0x82, "x"),
                                 ClientFrame(0x83, "x"), ClientFrame(0x09, "p"), ClientFrame(0x89, std::string(126, 'p')),
                                 ClientFrame(0x80, "x"), ClientFrame(0x01, "a") + ClientFrame(0x81, "b"),
                                 std::string("\x81\xFF\x80\x00\x00\x00\x00\x00\x00\x00", 10)}) {
    pbh::WsDecoder e;
    std::vector<pbh::WsDecoder::Message> o;
    CHECK(!e.Feed(bad, &o));
    CHECK(!e.Feed(ClientFrame(0x81, "after"), &o) && o.empty());
  }
  // Message cap: a declared length past kMaxWsMessage fails at the header, before any payload.
  pbh::WsDecoder cap;
  std::string header("\x81\xFF", 2);
  uint64_t n = pbh::kMaxWsMessage + 1;
  for (int i = 7; i >= 0; i--) header += static_cast<char>((n >> (i * 8)) & 0xff);
  std::vector<pbh::WsDecoder::Message> o;
  CHECK(!cap.Feed(header, &o));
  // Fragments adding up past the cap.
  pbh::WsDecoder frag;
  std::string half(pbh::kMaxWsMessage / 2 + 1, 'a');
  CHECK(frag.Feed(ClientFrame(0x01, half), &o));
  CHECK(!frag.Feed(ClientFrame(0x80, half), &o));
  // Server frames: unmasked, FIN, the length forms.
  CHECK(pbh::WsFrame(pbh::WsOpcode::Text, "Hello") == std::string("\x81\x05Hello"));
  std::string f126 = pbh::WsFrame(pbh::WsOpcode::Text, std::string(200, 'a'));
  CHECK(f126.size() == 204 && static_cast<uint8_t>(f126[1]) == 126 && static_cast<uint8_t>(f126[3]) == 200);
  std::string f127 = pbh::WsFrame(pbh::WsOpcode::Text, big);
  CHECK(f127.size() == 10 + big.size() && static_cast<uint8_t>(f127[1]) == 127);
  CHECK(pbh::WsFrame(pbh::WsOpcode::Pong, "") == std::string("\x8A\x00", 2));
}

void TestSecrets() {
  CHECK(pbh::InspectorSurfaceId("t1") == "t1#inspector");
  CHECK(pbh::InspectorOwner("t1#inspector") == std::optional<std::string>("t1"));
  // = BrowserHostProtocolTests.inspectorSurfaceIdsMatchTheHost.
  for (const char* no : {"t1", "#inspector", "t1#inspectorx", "t1#Inspector", "", "a#b#inspector"}) {
    CHECK_CTX(!pbh::InspectorOwner(no), no);
  }
  CHECK(pbh::IsValidTabId("t-1.x_y") && !pbh::IsValidTabId("") && !pbh::IsValidTabId("a#b") &&
        !pbh::IsValidTabId("t1#inspector"));
  uint8_t a[16], b[16];
  for (uint8_t i = 0; i < 16; i++) {
    a[i] = static_cast<uint8_t>(i * 17);
    b[i] = static_cast<uint8_t>(255 - i);
  }
  CHECK(pbh::SecretHex(a) == "00112233445566778899aabbccddeeff");
  CHECK(pbh::ConstantTimeEqual("abc", "abc") && !pbh::ConstantTimeEqual("abc", "abd") &&
        !pbh::ConstantTimeEqual("abc", "abcd") && pbh::ConstantTimeEqual("", ""));
  CHECK(pbh::InspectorFrontendUrl(5123, "/inspector/00ff") ==
        "devtools://devtools/bundled/devtools_app.html?ws=127.0.0.1:5123/inspector/00ff");
  pbh::InspectorSecrets s;
  std::string pa = s.Add("t1#inspector", a);
  std::string pb = s.Add("t2#inspector", b);
  CHECK(pa == "/inspector/00112233445566778899aabbccddeeff" && s.size() == 2);
  for (const std::string& bad : {std::string(""), std::string("/inspector/"), pa + "?x", pa + "/", pa.substr(0, pa.size() - 1),
                                 std::string("/inspector/00112233445566778899AABBCCDDEEFF"), std::string("/json"),
                                 std::string("/inspector/00112233445566778899aabbccddeef0")}) {
    CHECK_CTX(!s.Claim(bad), bad.c_str());
  }
  CHECK(s.size() == 2);
  CHECK(s.Claim(pa) == std::optional<std::string>("t1#inspector"));
  CHECK(!s.Claim(pa));  // accepted once
  CHECK(s.size() == 1);
  // Replacing a surface's secret retires the old path.
  std::string pb2 = s.Add("t2#inspector", a);
  CHECK(!s.Claim(pb) && s.Claim(pb2) == std::optional<std::string>("t2#inspector"));
  s.Add("t3#inspector", b);
  s.Remove("t3#inspector");
  CHECK(s.size() == 0 && !s.Claim(pb));
}

void TestInspectorNav() {
  using pbh::Verdict;
  CHECK(pbh::InspectorNavVerdict("devtools://devtools/bundled/devtools_app.html?ws=127.0.0.1:1/inspector/x") == Verdict::Allow);
  CHECK(pbh::InspectorNavVerdict("devtools://devtools/bundled/panels/x.js") == Verdict::Allow);
  for (const char* bad : {"devtools://devtools/bundled/", "DEVTOOLS://devtools/bundled/devtools_app.html",
                          "devtools://devtools/remote/serve_file/x", "devtools://devtoolsx/bundled/a",
                          "devtools://devtools/bundled\\a", "devtools://devtools/bundled/a b", "devtools://devtools/bundled/a\n",
                          "https://example.com/", "about:blank", "chrome://settings", "javascript:1", "file:///etc/passwd",
                          "devtools:devtools/bundled/a", "devtools://user@devtools/bundled/a", ""}) {
    CHECK_CTX(pbh::InspectorNavVerdict(bad) == Verdict::BlockScheme, bad);
  }
  CHECK(pbh::UrlWithoutQuery("devtools://devtools/bundled/devtools_app.html?ws=127.0.0.1:1/inspector/ab") ==
        "devtools://devtools/bundled/devtools_app.html");
  CHECK(pbh::UrlWithoutQuery("devtools://devtools/bundled/a.html#ws=x?y") == "devtools://devtools/bundled/a.html");
  CHECK(pbh::UrlWithoutQuery("devtools://devtools") == "devtools://devtools");
  // Tabs and agents: devtools: stays blocked whatever the form.
  for (const char* u : {"devtools://devtools/bundled/devtools_app.html", "DevTools://devtools/bundled/devtools_app.html",
                        "devtools://devtools/bundled/devtools_app.html?ws=127.0.0.1:1/inspector/x"}) {
    CHECK_CTX(pbh::ClassifyUrl(u, pbh::Origin::Agent) == Verdict::BlockScheme, u);
    CHECK_CTX(pbh::ClassifyUrl(u, pbh::Origin::Person) == Verdict::BlockScheme, u);
  }
}

// #1707: the section's clicks reach the host with no Runtime.enable, and nobody else; other bindings are the frontend's.
void TestSectionBinding() {
  const char* ours = R"({"method":"Runtime.bindingCalled","params":{"name":"percolatorSectionClick","payload":"{}","executionContextId":3}})";
  const char* other = R"({"method":"Runtime.bindingCalled","params":{"name":"theirs","payload":"{}","executionContextId":3}})";
  DevToolsRouter r;
  auto in = r.FromPage(ours);
  CHECK(in.to_host && !in.to_inspector);
  in = r.FromPage(other);
  CHECK(!in.to_host && !in.to_inspector);
  r.OpenInspector();
  r.FromInspector(Frontend(1, "Runtime.enable"), 200);
  in = r.FromPage(ours);
  CHECK(in.to_host && !in.to_inspector);
  in = r.FromPage(other);
  CHECK(!in.to_host && in.to_inspector);
  CHECK(pbh::IsTabOp("section") && !pbh::IsInspectorSurfaceOp("section") && !pbh::GivesAgentControl("section"));
}

void TestInspectorOps() {
  // = BrowserHostProtocolTests.opAndEventNames (BrowserHostInspectorClosedReason.allCases).
  CHECK(std::string(pbh::kEventInspectorClosed) == "inspector.closed");
  CHECK(std::string(pbh::kInspectorClosedCrashed) == "crashed" &&
        std::string(pbh::kInspectorClosedInspectorCrashed) == "inspectorCrashed" &&
        std::string(pbh::kInspectorClosedDisconnected) == "disconnected" && std::string(pbh::kInspectorClosedGone) == "closed");
  CHECK(pbh::IsTabOp("inspector.open") && pbh::IsTabOp("inspector.close"));
  CHECK(!pbh::GivesAgentControl("inspector.open") && !pbh::GivesAgentControl("inspector.close"));
  for (const char* op : {"geometry", "input", "viewer", "remoteinput"}) CHECK_CTX(pbh::IsInspectorSurfaceOp(op), op);
  for (const char* op : {"cdp", "nav", "tab.destroy", "screencast", "zoom", "answer", "appearance", "inspector.open",
                         "inspector.close", "back", "reload"}) {
    CHECK_CTX(!pbh::IsInspectorSurfaceOp(op), op);
  }
}

}  // namespace

int main() {
  TestScan();
  TestRouterReplies();
  TestRouterInflightCap();
  TestRouterEvents();
  TestRouterDisables();
  TestRouterClose();
  TestScanValues();
  TestRouterHostTwoPhase();
  TestRouterCloseRestores();
  TestSha1Base64();
  TestHandshake();
  TestFrames();
  TestSecrets();
  TestInspectorNav();
  TestInspectorOps();
  TestSectionBinding();
  return pbh_test::TestExit("inspector");
}
