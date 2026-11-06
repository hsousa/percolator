// Tests for the host's small pure units: args.h, page_rules.h, cdp_policy.h, event_limiter.h, output_budget.h.
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cstdint>
#include <string>
#include <vector>

#include "../src/args.h"
#include "../src/cdp_policy.h"
#include "../src/event_limiter.h"
#include "../src/output_budget.h"
#include "../src/page_rules.h"
#include "test_main.h"

using pbh::Origin;
using pbh::Verdict;

namespace {

void TestParseArgs() {
  pbh::HostArgs a;
  const char* ok[] = {"host", "--socket", "/run/s.sock", "--profile=/p", "--log-net-log=/x"};
  CHECK(pbh::ParseArgs(5, ok, &a));
  CHECK(a.socket == "/run/s.sock" && a.profile == "/p");
  pbh::HostArgs b;
  const char* relative[] = {"host", "--socket=/s", "--profile", "rel"};
  CHECK(!pbh::ParseArgs(4, relative, &b));
  pbh::HostArgs c;
  const char* dangling[] = {"host", "--profile", "/p", "--socket"};
  CHECK(!pbh::ParseArgs(4, dangling, &c));
  pbh::HostArgs d;
  const char* none[] = {"host"};
  CHECK(!pbh::ParseArgs(1, none, &d));
}

void TestPrepareProfile() {
  char tmpl[] = "/tmp/pbh-units.XXXXXX";
  char* base = mkdtemp(tmpl);
  CHECK(base != nullptr);
  if (!base) return;
  std::string root = base;
  std::string fresh = root + "/fresh";
  CHECK(pbh::PrepareProfile(fresh));
  struct stat st{};
  CHECK(lstat(fresh.c_str(), &st) == 0 && S_ISDIR(st.st_mode) && (st.st_mode & 0777) == 0700);
  CHECK(pbh::PrepareProfile(fresh));  // existing, ours, 0700
  std::string open = root + "/open";
  CHECK(mkdir(open.c_str(), 0700) == 0 && chmod(open.c_str(), 0755) == 0);
  CHECK(!pbh::PrepareProfile(open));
  std::string link = root + "/link";
  CHECK(symlink(fresh.c_str(), link.c_str()) == 0);
  CHECK(!pbh::PrepareProfile(link));
  std::string file = root + "/file";
  FILE* f = fopen(file.c_str(), "w");
  if (f) fclose(f);
  chmod(file.c_str(), 0600);
  CHECK(!pbh::PrepareProfile(file));
  CHECK(!pbh::PrepareProfile(root + "/missing/child"));
  unlink(link.c_str());
  unlink(file.c_str());
  rmdir(open.c_str());
  rmdir(fresh.c_str());
  rmdir(root.c_str());
}

void TestNumAndOriginArgs() {
  pbh::ArgMap m{{"w", "800"}, {"neg", "-2.5"}, {"exp", "1e3"}, {"hex", "0x10"}, {"sp", " 5"},  {"inf", "inf"},
                {"nan", "nan"}, {"junk", "5px"}, {"empty", ""}, {"long", std::string(65, '1')}};
  double v = 0;
  bool present = true;
  CHECK(pbh::NumArg(m, "absent", &v, &present) && !present);
  CHECK(pbh::NumArg(m, "w", &v, &present) && present && v == 800);
  CHECK(pbh::NumArg(m, "neg", &v, &present) && v == -2.5);
  CHECK(pbh::NumArg(m, "exp", &v, &present) && v == 1000);
  for (const char* bad : {"hex", "sp", "inf", "nan", "junk", "empty", "long"}) {
    CHECK_CTX(!pbh::NumArg(m, bad, &v, &present), bad);
  }
  Origin o = Origin::Person;
  CHECK(pbh::OriginArg({}, Origin::Agent, &o) && o == Origin::Agent);
  CHECK(pbh::OriginArg({{"origin", "person"}}, Origin::Agent, &o) && o == Origin::Person);
  CHECK(pbh::OriginArg({{"origin", "agent"}}, Origin::Person, &o) && o == Origin::Agent);
  CHECK(!pbh::OriginArg({{"origin", "Agent"}}, Origin::Person, &o));
  CHECK(!pbh::OriginArg({{"origin", ""}}, Origin::Person, &o));
}

void TestEvenPointsAndClip() {
  CHECK(pbh::EvenPoints(801, 1) == 800);
  CHECK(pbh::EvenPoints(900.4, 2) == 900);
  CHECK(pbh::EvenPoints(700.6, 2) == 701);
  CHECK(pbh::EvenPoints(1463, 1) == 1462);
  CHECK(pbh::EvenPoints(1, 1) == 2);
  CHECK(pbh::EvenPoints(101, 1.5) == 101);  // 151.5 rounds to 152
  CHECK(pbh::EvenPoints(101, 3) == 100);

  const std::string ell = "\xE2\x80\xA6";
  CHECK(pbh::Clip("abc", 3) == "abc");
  CHECK(pbh::Clip("abcd", 3) == "abc" + ell);
  CHECK(pbh::Clip("a\xC3\xA9", 2) == "a" + ell);                  // never splits é
  CHECK(pbh::Clip("a\xC3\xA9", 3) == "a\xC3\xA9");
  CHECK(pbh::Clip("\xF0\x9F\x98\x80z", 3) == ell);                 // 4-byte emoji dropped whole
  CHECK(pbh::Clip("\xF0\x9F\x98\x80z", 4) == "\xF0\x9F\x98\x80" + ell);
  CHECK(pbh::Clip("xyz", 0) == ell);

  CHECK(pbh::IsHttpScheme("http://a"));
  CHECK(pbh::IsHttpScheme("HTTPS://a"));
  CHECK(!pbh::IsHttpScheme("httpx://a"));
  CHECK(!pbh::IsHttpScheme("javascript:alert(1)"));
  CHECK(!pbh::IsHttpScheme("no-colon"));
  CHECK(!pbh::IsHttpScheme(""));
}

void TestSubresourceVerdict() {
  struct Row {
    const char* url;
    Verdict agent, person;
  };
  const Row rows[] = {
      {"http://127.0.0.1:8000/x.png", Verdict::BlockLocalNetwork, Verdict::Allow},
      {"https://localhost/api", Verdict::BlockLocalNetwork, Verdict::Allow},
      {"http://192.168.1.10/", Verdict::BlockLocalNetwork, Verdict::Allow},
      {"http://100.64.0.1/", Verdict::BlockLocalNetwork, Verdict::Allow},
      {"http://printer.local/", Verdict::BlockLocalNetwork, Verdict::Allow},
      {"ws://127.0.0.1:9/", Verdict::BlockLocalNetwork, Verdict::Allow},
      {"wss://10.0.0.1/socket", Verdict::BlockLocalNetwork, Verdict::Allow},
      {"WS://169.254.1.1/", Verdict::BlockLinkLocal, Verdict::BlockLinkLocal},
      {"http://169.254.169.254/latest/meta-data", Verdict::BlockLinkLocal, Verdict::BlockLinkLocal},
      {"https://[fe80::1]/", Verdict::BlockLinkLocal, Verdict::BlockLinkLocal},
      {"https://example.com/a.js", Verdict::Allow, Verdict::Allow},
      {"wss://example.com/live", Verdict::Allow, Verdict::Allow},
      {"data:text/plain,hi", Verdict::Allow, Verdict::Allow},
      {"blob:http://127.0.0.1/0b1f", Verdict::Allow, Verdict::Allow},
      {"chrome-extension://mhjfbmdgcfjbbpaeojofohoefgiehjai/x.js", Verdict::Allow, Verdict::Allow},
      {"about:blank", Verdict::Allow, Verdict::Allow},
      {"devtools://devtools/bundled/x", Verdict::Allow, Verdict::Allow},
  };
  for (const Row& r : rows) {
    CHECK_CTX(pbh::SubresourceVerdict(r.url, Origin::Agent) == r.agent, r.url);
    CHECK_CTX(pbh::SubresourceVerdict(r.url, Origin::Person) == r.person, r.url);
  }
}

void TestOriginState() {
  // Toward Agent: at once.
  pbh::OriginState s(Origin::Person);
  s.Request(Origin::Agent);
  CHECK(s.current() == Origin::Agent && !s.pending());
  // Toward Person: only for the next main-frame navigation, current only once it commits.
  s.Request(Origin::Person);
  CHECK(s.current() == Origin::Agent && s.pending());
  CHECK(s.OnNavigationStart(false) == Origin::Person);
  CHECK(s.current() == Origin::Agent);                  // subresources of the old page stay Agent
  CHECK(s.OnNavigationStart(true) == Origin::Person);   // its redirects use the new origin
  s.OnCommit();
  CHECK(s.current() == Origin::Person && !s.pending());
  // Page-initiated navigation: the current origin.
  CHECK(s.OnNavigationStart(false) == Origin::Person);

  // A Person nav that never commits (blocked) leaves Agent; the next page-initiated nav is Agent again.
  pbh::OriginState b(Origin::Agent);
  b.Request(Origin::Person);
  CHECK(b.OnNavigationStart(false) == Origin::Person);
  CHECK(b.current() == Origin::Agent);
  CHECK(b.OnNavigationStart(false) == Origin::Agent);
  b.OnCommit();
  CHECK(b.current() == Origin::Agent);

  // cdp (agent control) mid-navigation: everything Agent, including the in-flight load's redirects and commit.
  pbh::OriginState c(Origin::Agent);
  c.Request(Origin::Person);
  CHECK(c.OnNavigationStart(false) == Origin::Person);
  CHECK(pbh::GivesAgentControl("cdp"));
  c.AgentControl();
  CHECK(c.OnNavigationStart(true) == Origin::Agent);
  c.OnCommit();
  CHECK(c.current() == Origin::Agent);
  // cdp clears a pending Person request.
  pbh::OriginState d(Origin::Agent);
  d.Request(Origin::Person);
  d.AgentControl();
  CHECK(!d.pending() && d.OnNavigationStart(false) == Origin::Agent);
  // From Person, cdp flips at once.
  pbh::OriginState e(Origin::Person);
  e.AgentControl();
  CHECK(e.current() == Origin::Agent);
  for (const char* op : {"input", "nav", "back", "reload", "geometry", "screencast", "zoom", "tab.create", ""}) {
    CHECK_CTX(!pbh::GivesAgentControl(op), op);
  }
}

pbh::CdpCall Call(const char* method) {
  pbh::CdpCall c;
  c.method = method;
  return c;
}

pbh::CdpCall Navigate(const char* url) {
  pbh::CdpCall c = Call("Page.navigate");
  c.has_url = true;
  c.url = url;
  return c;
}

pbh::CdpCall Keys(std::vector<std::string> commands, bool ok = true) {
  pbh::CdpCall c = Call("Input.dispatchKeyEvent");
  c.has_commands = true;
  c.commands_ok = ok;
  c.commands = std::move(commands);
  return c;
}

int Code(const pbh::CdpCall& c, Origin o = Origin::Agent) {
  auto r = pbh::CdpRefusal(c, o);
  return r ? r->code : 0;
}

std::string Message(const pbh::CdpCall& c, Origin o = Origin::Agent) {
  auto r = pbh::CdpRefusal(c, o);
  return r ? r->message : "";
}

void TestCdpPolicy() {
  for (const char* ok : {"Runtime.evaluate", "Runtime.callFunctionOn", "Page.captureScreenshot",
                         "Page.getLayoutMetrics", "Page.getNavigationHistory", "Emulation.setEmulatedMedia",
                         "Emulation.setDeviceMetricsOverride", "DOM.getDocument", "DOM.querySelector",
                         "Input.dispatchMouseEvent", "Input.insertText", "Accessibility.getFullAXTree",
                         "Log.enable", "Console.enable"}) {
    CHECK_CTX(Code(Call(ok)) == 0, ok);
  }
  for (const char* no : {"Target.getTargets", "Target.attachToTarget", "Browser.close", "Storage.clearDataForOrigin",
                         "IO.read", "Fetch.enable", "Network.enable", "Network.setCookie", "Runtime.evaluateX",
                         "Page.reload", "Page.setDownloadBehavior", "DOM.setFileInputFiles", "Emulation.setUserAgent",
                         "", "runtime.evaluate"}) {
    CHECK_CTX(Code(Call(no)) == -32601, no);
  }
  // Host-reserved screencast methods, ahead of everything else.
  for (const char* r : {"Page.startScreencast", "Page.stopScreencast", "Page.screencastFrameAck",
                        "Page.screencastVisibilityChanged"}) {
    pbh::CdpCall c = Call(r);
    c.has_session = true;
    CHECK_CTX(Message(c) == "reserved by the host", r);
  }
  pbh::CdpCall session = Call("Runtime.evaluate");
  session.has_session = true;
  CHECK(Code(session) == -32601 && Message(session) == "sessionId not allowed");

  // Page.navigate: url required, http/https only, then the page policy with the tab origin.
  CHECK(Code(Call("Page.navigate")) == -32602);
  for (const char* scheme : {"file:///etc/hosts", "javascript:alert(1)", "about:blank", "data:text/html,x",
                             "chrome://settings", "ftp://example.com/"}) {
    CHECK_CTX(Code(Navigate(scheme), Origin::Agent) == -32602, scheme);
    CHECK_CTX(Code(Navigate(scheme), Origin::Person) == -32602, scheme);
  }
  CHECK(Code(Navigate("https://example.com/"), Origin::Agent) == 0);
  CHECK(Code(Navigate("http://example.com/"), Origin::Person) == 0);
  CHECK(Message(Navigate("http://127.0.0.1:8000/"), Origin::Agent) == "url blocked: local-network");
  CHECK(Code(Navigate("http://127.0.0.1:8000/"), Origin::Person) == 0);
  CHECK(Code(Navigate("HTTP://192.168.1.1/"), Origin::Agent) == -32602);
  CHECK(Code(Navigate("http://2130706433/"), Origin::Agent) == -32602);  // 127.0.0.1 as one number
  CHECK(Message(Navigate("http://169.254.169.254/"), Origin::Person) == "url blocked: link-local");

  // Input.* editing commands: allowlisted, case-insensitive, never clipboard.
  CHECK(Code(Keys({"selectAll", "deleteBackward", "insertNewline"})) == 0);
  CHECK(Code(Keys({"SelectAll", "MoveLeftAndModifySelection"})) == 0);
  CHECK(Code(Keys({})) == 0);
  for (const char* bad : {"paste", "Paste", "copy", "cut", "pasteAndMatchStyle", "quickLookPreviewItems",
                          "selectAll:", "print", "", "openURL"}) {
    CHECK_CTX(Code(Keys({"moveLeft", bad})) == -32602, bad);
  }
  CHECK(Code(Keys({"moveLeft"}, false)) == -32602);
  pbh::CdpCall insert = Call("Input.insertText");
  CHECK(Code(insert) == 0);

  CHECK(pbh::IsAllowedEditingCommand("selectAll", true));
  CHECK(!pbh::IsAllowedEditingCommand("SelectAll", true));
  CHECK(pbh::IsAllowedEditingCommand("SELECTALL", false));
  CHECK(!pbh::IsAllowedEditingCommand("quickLookPreviewItems", true));
  CHECK(!pbh::IsAllowedEditingCommand("paste", false));
  CHECK(!pbh::IsAllowedEditingCommand("", false));
  CHECK(!pbh::IsAllowedEditingCommand(std::string(65, 'a'), false));
}

void TestEventLimiter() {
  pbh::EventLimiter l;
  double t = 1000;
  // Unlimited: tab-less and lifecycle events.
  for (int i = 0; i < 5000; i++) {
    CHECK(l.Offer("ready", "", {}, t));
    CHECK(l.Offer("tab.crashed", "t1", {}, t));
    CHECK(l.Offer("ctx", "t1", {}, t));
    CHECK(l.Offer("dialog", "", {}, t));  // no tab: not limited
  }
  CHECK(l.NextDue(t) < 0);

  // Dropped type: burst 5, then counted; one report a second.
  for (int i = 0; i < 5; i++) CHECK(l.Offer("dialog", "t1", {{"n", std::to_string(i)}}, t));
  CHECK(!l.Offer("dialog", "t1", {}, t));
  CHECK(!l.Offer("dialog", "t1", {}, t));
  CHECK(l.dropped_total() == 2);
  CHECK(l.Offer("dialog", "t2", {}, t));  // other tab: own bucket
  CHECK(l.Offer("popup", "t1", {}, t));   // other event: own bucket
  CHECK(l.NextDue(t) == 0);
  std::vector<pbh::EventLimiter::Out> due = l.TakeDue(t);
  CHECK(due.size() == 1 && due[0].event == "events.dropped" && due[0].tab == "t1" && due[0].data["count"] == "2" &&
        due[0].data["reason"] == "rate");
  CHECK(!l.Offer("dialog", "t1", {}, t + 0.5));  // 0.5 tokens back: still empty
  CHECK(l.TakeDue(t + 0.5).empty());             // next report not before t + 1
  double wait = l.NextDue(t + 0.5);
  CHECK(wait > 0.49 && wait < 0.51);
  due = l.TakeDue(t + 1.0);
  CHECK(due.size() == 1 && due[0].data["count"] == "1");
  CHECK(l.Offer("dialog", "t1", {}, t + 1.6));  // refilled 1/s

  // Coalesced type: burst 10, then the newest is held and delivered when a token is back (5/s).
  for (int i = 0; i < 10; i++) CHECK(l.Offer("title", "t3", {{"title", std::to_string(i)}}, t));
  CHECK(!l.Offer("title", "t3", {{"title", "x"}}, t));
  CHECK(!l.Offer("title", "t3", {{"title", "last"}}, t + 0.05));
  CHECK(l.dropped_total() == 3);  // coalescing drops nothing that matters: not counted
  wait = l.NextDue(t + 0.05);
  CHECK(wait > 0.14 && wait < 0.16);
  CHECK(l.TakeDue(t + 0.1).empty());
  due = l.TakeDue(t + 0.25);
  CHECK(due.size() == 1 && due[0].event == "title" && due[0].tab == "t3" && due[0].data["title"] == "last");
  // While held, newer offers replace it rather than overtaking it.
  CHECK(!l.Offer("title", "t3", {{"title", "a"}}, t + 0.25));
  CHECK(!l.Offer("title", "t3", {{"title", "b"}}, t + 0.3));
  due = l.TakeDue(t + 0.5);
  CHECK(due.size() == 1 && due[0].data["title"] == "b");

  // cdp: a big burst.
  int sent = 0;
  for (int i = 0; i < 1500; i++) sent += l.Offer("cdp", "t4", {}, t) ? 1 : 0;
  CHECK(sent == 1000);

  // ForgetTab: held state and unreported drops go.
  for (int i = 0; i < 40; i++) l.Offer("cursor", "t5", {{"type", std::to_string(i)}}, t);
  l.ForgetTab("t5");
  l.ForgetTab("t4");
  l.ForgetTab("t3");
  l.ForgetTab("t1");
  l.ForgetTab("t2");
  CHECK(l.TakeDue(t + 10).empty());
  CHECK(l.NextDue(t + 10) < 0);
  CHECK(l.Offer("cursor", "t5", {}, t + 10));  // fresh bucket

  for (const char* e : {"dialog", "popup", "nav.blocked", "cdp", "text", "cursor", "title", "url", "loading"}) {
    CHECK_CTX(pbh::EventLimiter::RuleFor(e).has_value(), e);
  }
  for (const char* e : {"ready", "ctx", "tab.crashed", "download.cancelled", "key.unhandled", "events.dropped"}) {
    CHECK_CTX(!pbh::EventLimiter::RuleFor(e).has_value(), e);
  }
}

void TestOutputBudget() {
  using A = pbh::OutputBudget::Action;
  pbh::OutputBudget b({100, 300, 20});
  CHECK(b.Admit(0, 50, true) == A::Queue);
  CHECK(b.Admit(50, 50, true) == A::Queue);   // exactly at the cap
  CHECK(b.Admit(60, 50, true) == A::Shed);
  CHECK(b.shedding());
  CHECK(b.Admit(0, 1, true) == A::Shed);      // keeps shedding until drained
  CHECK(b.Admit(250, 40, false) == A::Queue);  // replies are never shed
  CHECK(b.Admit(250, 60, false) == A::Overflow);
  CHECK(b.Drained(30) == 0);
  CHECK(b.shedding());
  CHECK(b.Drained(20) == 2);
  CHECK(!b.shedding());
  CHECK(b.Drained(0) == 0);
  CHECK(b.Admit(0, 10, true) == A::Queue);
  CHECK(b.total_dropped() == 2);
  pbh::OutputLimits d;
  CHECK(d.event_cap == (size_t{64} << 20) && d.hard_cap > d.event_cap && d.low_water < d.event_cap);
}

}  // namespace

int main() {
  TestParseArgs();
  TestPrepareProfile();
  TestNumAndOriginArgs();
  TestEvenPointsAndClip();
  TestSubresourceVerdict();
  TestOriginState();
  TestCdpPolicy();
  TestEventLimiter();
  TestOutputBudget();
  return pbh_test::TestExit("units");
}
