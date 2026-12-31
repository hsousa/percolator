// Tests for the host's small pure units: args.h (incl. ReadToken, LockInstance, tab op ranges: create w/h, geometry,
// zoom, screencast), tab_manager.h TabLimitReached (17th tab), peer_verify.h (Team ID), page_rules.h, cdp_policy.h (incl.
// CdpGate: refusal before rate limit, -32000), event_limiter.h, output_budget.h, nav_policy.h, rate_limiter.h,
// input_policy.h, activity_counter.h, native_ui.h, remote_input.h, shutdown_children.h (#453: spawns /bin/sh children).
#include <errno.h>
#include <fcntl.h>
#include <spawn.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include <cmath>
#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <vector>

#include "../src/activity_counter.h"
#include "../src/args.h"
#include "../src/peer_verify.h"
#include "../src/cdp_policy.h"
#include "../src/event_limiter.h"
#include "../src/favicon.h"
#include "../src/input_policy.h"
#include "../src/launch_switches.h"
#include "../src/nav_policy.h"
#include "../src/native_ui.h"
#include "../src/output_budget.h"
#include "../src/page_background.h"
#include "../src/page_rules.h"
#include "../src/rate_limiter.h"
#include "../src/remote_input.h"
#include "../src/shutdown_children.h"
#include "../src/site_clear.h"
#include "../src/stall_watch.h"
#include "../src/swipe_nav.h"
#include "../src/protocol.h"
#include "../src/tab_manager.h"
#include "test_main.h"

using pbh::Origin;
using pbh::Verdict;

namespace {

void TestParseArgs() {
  pbh::HostArgs a;
  const char* ok[] = {"host", "--socket", "/run/s.sock", "--profile=/p", "--log-net-log=/x", "--token-fd", "3"};
  CHECK(pbh::ParseArgs(7, ok, &a));
  CHECK(a.socket == "/run/s.sock" && a.profile == "/p" && a.token_fd == 3);
  CHECK(a.native_timeout == 60);
  pbh::HostArgs e;
  const char* eq[] = {"host", "--socket=/s", "--profile=/p", "--token-fd=17"};
  CHECK(pbh::ParseArgs(4, eq, &e) && e.token_fd == 17);
  pbh::HostArgs b;
  const char* relative[] = {"host", "--socket=/s", "--profile", "rel", "--token-fd=3"};
  CHECK(!pbh::ParseArgs(5, relative, &b));
  pbh::HostArgs c;
  const char* dangling[] = {"host", "--profile", "/p", "--token-fd=3", "--socket"};
  CHECK(!pbh::ParseArgs(5, dangling, &c));
  pbh::HostArgs d;
  const char* none[] = {"host"};
  CHECK(!pbh::ParseArgs(1, none, &d));
  // No unauthenticated mode: --token-fd absent = usage error (exit 64).
  pbh::HostArgs f;
  const char* no_token[] = {"host", "--socket=/s", "--profile=/p"};
  CHECK(!pbh::ParseArgs(3, no_token, &f));
  for (const char* bad : {"--token-fd=", "--token-fd=-1", "--token-fd=3x", "--token-fd= 3", "--token-fd=+3",
                          "--token-fd=0x3", "--token-fd=99999999999", "--token-fd=0", "--token-fd=1",
                          "--token-fd=2", "--token-fd=00"}) {
    pbh::HostArgs g;
    const char* argv[] = {"host", "--socket=/s", "--profile=/p", bad};
    CHECK_CTX(!pbh::ParseArgs(4, argv, &g), bad);
  }
  pbh::HostArgs h;
  const char* dangling_fd[] = {"host", "--socket=/s", "--profile=/p", "--token-fd"};
  CHECK(!pbh::ParseArgs(4, dangling_fd, &h));
  CHECK(pbh::kExitUsage == 64 && pbh::kExitLocked == 75);
  // #344 test seam: --native-timeout 1...60 (only shortens the 60 s deadline); anything else = exit 64.
  pbh::HostArgs n;
  const char* timeout[] = {"host", "--socket=/s", "--profile=/p", "--token-fd=3", "--native-timeout", "3"};
  CHECK(pbh::ParseArgs(6, timeout, &n) && n.native_timeout == 3);
  pbh::HostArgs m;
  const char* sixty[] = {"host", "--socket=/s", "--profile=/p", "--token-fd=3", "--native-timeout=60"};
  CHECK(pbh::ParseArgs(5, sixty, &m) && m.native_timeout == 60);
  for (const char* bad : {"--native-timeout=0", "--native-timeout=61", "--native-timeout=x", "--native-timeout=",
                          "--native-timeout=100", "--native-timeout=-1", "--native-timeout=03"}) {
    pbh::HostArgs b2;
    const char* argv[] = {"host", "--socket=/s", "--profile=/p", "--token-fd=3", bad};
    CHECK_CTX(!pbh::ParseArgs(5, argv, &b2), bad);
  }
}

// A pipe holding `content`, write end closed (as the daemon does before spawning the host). Returns the read end.
int TokenPipe(const std::string& content) {
  int p[2];
  if (pipe(p) != 0) return -1;
  if (!content.empty() && write(p[1], content.data(), content.size()) != static_cast<ssize_t>(content.size())) {
    close(p[0]);
    p[0] = -1;
  }
  close(p[1]);
  return p[0];
}

bool IsClosed(int fd) { return fcntl(fd, F_GETFD) == -1 && errno == EBADF; }

void TestReadToken() {
  std::string hex(64, 'a');
  for (int i = 0; i < 64; i++) hex[static_cast<size_t>(i)] = "0123456789abcdef"[i % 16];
  struct Row {
    std::string content;
    bool ok;
  };
  std::vector<Row> rows = {
      {hex + "\n", true},
      {hex, true},  // EOF without a newline
      {"", false},  // empty
      {hex.substr(1) + "\n", false},
      {hex + "0\n", false},
      {"A" + hex.substr(1) + "\n", false},  // uppercase
      {"g" + hex.substr(1) + "\n", false},  // non-hex
      {hex + "\r\n", false},
      {hex + "\nx", false},  // trailing garbage
      {hex + "\n\n", false},
      {" " + hex + "\n", false},
      {std::string(200, 'a'), false},  // over 128 bytes, no newline
  };
  for (const Row& r : rows) {
    int fd = TokenPipe(r.content);
    CHECK(fd >= 0);
    std::optional<std::string> t = pbh::ReadToken(fd);
    CHECK_CTX(t.has_value() == r.ok, r.content.c_str());
    if (r.ok) CHECK(t && *t == hex);
    CHECK_CTX(IsClosed(fd), "fd closed after reading");
  }
  // A closed/never-open descriptor.
  int fd = TokenPipe("x");
  close(fd);
  CHECK(!pbh::ReadToken(fd));
  CHECK(!pbh::ReadToken(-1));
  // Split across writes: read until the newline.
  int p[2];
  CHECK(pipe(p) == 0);
  CHECK(write(p[1], hex.data(), 30) == 30);
  CHECK(write(p[1], hex.data() + 30, 34) == 34);
  CHECK(write(p[1], "\n", 1) == 1);
  close(p[1]);
  std::optional<std::string> split = pbh::ReadToken(p[0]);
  CHECK(split && *split == hex);
  CHECK(IsClosed(p[0]));
}

void TestSocketDirIsOurs() {
  char tmpl[] = "/tmp/pbh-dir.XXXXXX";
  char* base = mkdtemp(tmpl);
  CHECK(base != nullptr);
  if (!base) return;
  std::string root = base;
  std::string error;
  CHECK(chmod(root.c_str(), 0700) == 0);
  CHECK(pbh::SocketDirIsOurs(root + "/s.sock", &error));  // good dir
  CHECK(!pbh::SocketDirIsOurs(root + "/missing/s.sock", &error) && !error.empty());  // missing
  CHECK(!pbh::SocketDirIsOurs("s.sock", &error) && !error.empty());  // relative, no slash
  CHECK(!pbh::SocketDirIsOurs("rel/s.sock", &error) && !error.empty());  // relative
  CHECK(!pbh::SocketDirIsOurs("", &error));
  std::string open = root + "/open";
  CHECK(mkdir(open.c_str(), 0755) == 0 && chmod(open.c_str(), 0755) == 0);
  CHECK(!pbh::SocketDirIsOurs(open + "/s.sock", &error));  // mode 0755
  std::string tight = root + "/tight";
  CHECK(mkdir(tight.c_str(), 0500) == 0 && chmod(tight.c_str(), 0500) == 0);
  CHECK(!pbh::SocketDirIsOurs(tight + "/s.sock", &error));  // not exactly 0700
  std::string link = root + "/link";
  CHECK(symlink(root.c_str(), link.c_str()) == 0);
  CHECK(!pbh::SocketDirIsOurs(link + "/s.sock", &error));  // symlinked dir (target is a good 0700 dir)
  // Not ours: /var/root-like dirs owned by another uid with mode 0700 are unreadable to us; skip unless root-owned
  // dir with 0700 exists and is not ours (only when not running as root).
  struct stat st{};
  if (geteuid() != 0 && lstat("/private/var/root", &st) == 0 && st.st_uid != geteuid()) {
    CHECK(!pbh::SocketDirIsOurs("/private/var/root/s.sock", &error));
  }
  rmdir(tight.c_str());
  unlink(link.c_str());
  rmdir(open.c_str());
  rmdir(root.c_str());
}

void TestLockInstance() {
  char tmpl[] = "/tmp/pbh-lock.XXXXXX";
  char* base = mkdtemp(tmpl);
  CHECK(base != nullptr);
  if (!base) return;
  std::string dir = base;
  std::string sock = dir + "/s.sock";
  std::string error;
  int fd = -1;
  CHECK(pbh::LockInstance(sock, &fd, &error) == pbh::LockResult::Locked);
  CHECK(fd >= 0 && (fcntl(fd, F_GETFD) & FD_CLOEXEC));
  struct stat st{};
  CHECK(lstat((sock + ".lock").c_str(), &st) == 0 && S_ISREG(st.st_mode) && (st.st_mode & 0777) == 0600);
  // A second instance on the same socket: held (exit 75), even from this process (flock is per open file).
  int fd2 = -1;
  CHECK(pbh::LockInstance(sock, &fd2, &error) == pbh::LockResult::Held);
  CHECK(fd2 < 0);
  close(fd);
  // Released (the holder exited): taken again; the file was never unlinked.
  CHECK(pbh::LockInstance(sock, &fd2, &error) == pbh::LockResult::Locked);
  close(fd2);
  CHECK(access((sock + ".lock").c_str(), F_OK) == 0);
  // Held by a process that died: the kernel released it.
  pid_t child = fork();
  if (child == 0) {
    int cfd = -1;
    std::string cerr;
    _exit(pbh::LockInstance(sock, &cfd, &cerr) == pbh::LockResult::Locked ? 0 : 1);
  }
  int status = 0;
  CHECK(child > 0 && waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
  int fd3 = -1;
  CHECK(pbh::LockInstance(sock, &fd3, &error) == pbh::LockResult::Locked);
  close(fd3);
  // The lock path a symlink: refused (not followed), the target untouched.
  std::string target = dir + "/target";
  std::string linked = dir + "/l.sock";
  CHECK(symlink(target.c_str(), (linked + ".lock").c_str()) == 0);
  int fd4 = -1;
  CHECK(pbh::LockInstance(linked, &fd4, &error) == pbh::LockResult::Error);
  CHECK(fd4 < 0 && !error.empty() && access(target.c_str(), F_OK) != 0);
  // A directory in its place: refused.
  std::string dsock = dir + "/d.sock";
  CHECK(mkdir((dsock + ".lock").c_str(), 0700) == 0);
  CHECK(pbh::LockInstance(dsock, &fd4, &error) == pbh::LockResult::Error);
  rmdir((dsock + ".lock").c_str());
  unlink((linked + ".lock").c_str());
  unlink((sock + ".lock").c_str());
  rmdir(dir.c_str());
}

void TestTeamRequirement() {
  CHECK(pbh::IsValidTeamId("ABCDE12345"));
  for (const char* bad : {"", "ABCDE1234", "ABCDE123456", "abcde12345", "ABCDE 1234", "ABCDE\"1234", "ABCDE-1234"}) {
    CHECK_CTX(!pbh::IsValidTeamId(bad), bad);
    CHECK_CTX(pbh::TeamRequirement(bad).empty(), bad);
  }
  CHECK(pbh::TeamRequirement("ABCDE12345") == "anchor apple generic and certificate leaf[subject.OU] = \"ABCDE12345\"");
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

  // Event field clips: url fields at kMaxUrlLength (2 MiB), title at 4096 B.
  CHECK(pbh::kMaxEventTitle == 4096);
  const std::string url_max(pbh::kMaxUrlLength, 'u');
  CHECK(pbh::ClipEventUrl(url_max) == url_max);
  CHECK(pbh::ClipEventUrl(url_max + "x") == url_max + ell);
  const std::string title_max(pbh::kMaxEventTitle, 't');
  CHECK(pbh::ClipEventTitle(title_max) == title_max);
  CHECK(pbh::ClipEventTitle(title_max + "x") == title_max + ell);
  // A 2-byte char straddling the 4096 boundary is dropped whole.
  const std::string straddle = std::string(pbh::kMaxEventTitle - 1, 't') + "\xC3\xA9";
  CHECK(pbh::ClipEventTitle(straddle) == std::string(pbh::kMaxEventTitle - 1, 't') + ell);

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
  for (const char* op : {"input", "find", "nav", "back", "reload", "geometry", "screencast", "zoom", "tab.create", ""}) {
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
                         "", "runtime.evaluate", "Page.navigateToHistoryEntry", "Runtime.compileScript",
                         "Runtime.runScript", "Page.setInterceptFileChooserDialog"}) {
    CHECK_CTX(Code(Call(no)) == -32601, no);
  }
  pbh::CdpCall files_session = Call("DOM.setFileInputFiles");
  files_session.has_session = true;
  CHECK(Code(files_session) == -32601);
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

  // #1707: an agent runs in the page's own world only. DOM.resolveNode would hand callFunctionOn an object of another.
  for (const char* m : {"Runtime.evaluate", "Runtime.callFunctionOn", "DOM.resolveNode"}) {
    pbh::CdpCall c = Call(m);
    c.names_context = true;
    CHECK_CTX(Code(c) == -32602 && Code(c, Origin::Person) == -32602, m);
    CHECK_CTX(Message(c) == "choosing a JavaScript context isn't allowed", m);
  }
  for (const char* key : {"contextId", "uniqueContextId", "executionContextId"}) CHECK_CTX(pbh::IsContextParam(key), key);
  for (const char* key : {"", "objectId", "contextid", "expression"}) CHECK_CTX(!pbh::IsContextParam(key), key);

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

void TestCdpDragAndScriptLimits() {
  using FS = pbh::CdpCall::FilesState;
  auto drag = [](bool has_data, bool is_object, FS files) {
    pbh::CdpCall c = Call("Input.dispatchDragEvent");
    c.has_data = has_data;
    c.data_is_object = is_object;
    c.files_state = files;
    return c;
  };
  CHECK(Code(drag(true, true, FS::Absent)) == 0);
  CHECK(Code(drag(true, true, FS::EmptyArray)) == 0);
  CHECK(Code(drag(true, true, FS::NonEmpty)) == -32601);   // files: ["/etc/passwd"]
  CHECK(Code(drag(true, true, FS::WrongType)) == -32601);  // files: "x"
  CHECK(Code(drag(false, false, FS::Absent)) == -32601);   // data missing
  CHECK(Code(drag(true, false, FS::Absent)) == -32601);    // data not an object
  CHECK(Code(drag(true, true, FS::NonEmpty), Origin::Person) == -32601);
  // Other Input.* methods are not affected by the drag fields.
  pbh::CdpCall other = Call("Input.dispatchMouseEvent");
  other.files_state = FS::NonEmpty;
  CHECK(Code(other) == 0);

  for (const char* m : {"Runtime.evaluate", "Runtime.callFunctionOn"}) {
    pbh::CdpCall c = Call(m);
    c.has_script = true;
    c.script_len = 65536;
    CHECK_CTX(Code(c) == 0, m);
    c.script_len = 65537;
    CHECK_CTX(Code(c) == -32602, m);
    c.script_len = 0;
    CHECK_CTX(Code(c) == 0, m);
  }
  pbh::CdpCall nav = Call("Page.captureScreenshot");
  nav.has_script = true;
  nav.script_len = 1 << 20;
  CHECK(Code(nav) == 0);  // only the two script methods are capped
}

void TestAuditAndFnv() {
  CHECK(pbh::Fnv1a("") == 0xcbf29ce484222325ull);
  CHECK(pbh::Fnv1a("a") == 0xaf63dc4c8601ec8cull);
  CHECK(pbh::Fnv1a("foobar") == 0x85944171f73967e8ull);
  CHECK(pbh::AuditLine("t1", "Runtime.evaluate", "foobar", std::nullopt) ==
        "cdp.audit tab=t1 method=Runtime.evaluate len=6 fnv1a=85944171f73967e8 verdict=ok");
  CHECK(pbh::AuditLine("t1", "Runtime.evaluate", "", std::nullopt) ==
        "cdp.audit tab=t1 method=Runtime.evaluate len=0 fnv1a=cbf29ce484222325 verdict=ok");
  std::string secret = "document.cookie + 'hunter2'";
  std::string line = pbh::AuditLine("t2", "Runtime.callFunctionOn", secret, pbh::CdpError{-32602, "script too large"});
  CHECK(line.find("hunter2") == std::string::npos && line.find("cookie") == std::string::npos);
  CHECK(line.find("len=27 ") != std::string::npos);
  CHECK(line.find("verdict=refused:script_too_large") != std::string::npos);
  CHECK(line.find('\n') == std::string::npos);
  // Spaces in a tab id or method can't forge extra key=value pairs.
  std::string forged = pbh::AuditLine("t verdict=ok", "m\nx", "", std::nullopt);
  CHECK(forged.find('\n') == std::string::npos);
  CHECK(forged.find("tab=t_verdict=ok ") != std::string::npos);
  CHECK(pbh::IsDroppedDevToolsEvent("Network.requestWillBeSent"));
  CHECK(pbh::IsDroppedDevToolsEvent("Network.webSocketCreated"));
  CHECK(pbh::IsDroppedDevToolsEvent("Network."));
  CHECK(!pbh::IsDroppedDevToolsEvent("Page.frameNavigated"));
  CHECK(!pbh::IsDroppedDevToolsEvent("Runtime.consoleAPICalled"));
  CHECK(!pbh::IsDroppedDevToolsEvent("NetworkX.y"));
  CHECK(!pbh::IsDroppedDevToolsEvent("network.x"));
  CHECK(!pbh::IsDroppedDevToolsEvent(""));
}

void TestCheckNavigation() {
  using pbh::NavEntry;
  struct Row {
    std::string url;
    Origin origin;
    NavEntry entry;
    Verdict want;
  };
  const std::string longOk = "https://example.com/" + std::string(8192 - 20, 'a');
  const std::string longBad = longOk + "a";
  std::vector<Row> rows;
  for (NavEntry e : {NavEntry::Nav, NavEntry::Cdp}) {
    for (Origin o : {Origin::Agent, Origin::Person}) {
      rows.push_back({"https://example.com/", o, e, Verdict::Allow});
      rows.push_back({"http://example.com/x?y#z", o, e, Verdict::Allow});
      // ADR 0022: the daemon's nav/create may open a local file; an agent's cdp Page.navigate never.
      rows.push_back({"file:///etc/hosts", o, e, e == NavEntry::Nav ? Verdict::Allow : Verdict::BlockScheme});
      rows.push_back({"javascript:alert(1)", o, e, Verdict::BlockScheme});
      rows.push_back({"data:text/html,x", o, e, Verdict::BlockScheme});
      rows.push_back({"http://169.254.169.254/", o, e, Verdict::BlockLinkLocal});
      rows.push_back({"", o, e, Verdict::BlockMalformed});
      rows.push_back({longOk, o, e, Verdict::Allow});
      rows.push_back({longBad, o, e, Verdict::BlockMalformed});
    }
    rows.push_back({"http://127.0.0.1:8000/", Origin::Agent, e, Verdict::BlockLocalNetwork});
    rows.push_back({"http://127.0.0.1:8000/", Origin::Person, e, Verdict::Allow});
  }
  rows.push_back({"about:blank", Origin::Person, NavEntry::Nav, Verdict::Allow});
  rows.push_back({"about:blank", Origin::Agent, NavEntry::Nav, Verdict::BlockScheme});
  rows.push_back({"about:blank", Origin::Person, NavEntry::Cdp, Verdict::BlockScheme});
  rows.push_back({"about:blank", Origin::Agent, NavEntry::Cdp, Verdict::BlockScheme});
  CHECK(longOk.size() == 8192 && longBad.size() == 8193);
  for (const Row& r : rows) {
    CHECK_CTX(pbh::CheckNavigation(r.url, r.origin, r.entry) == r.want, r.url.substr(0, 60).c_str());
  }
  // The 8 KiB cap is checked before classification, so an over-long blocked URL reports "malformed".
  CHECK(pbh::CheckNavigation("file:///" + std::string(9000, 'a'), Origin::Person, NavEntry::Nav) ==
        Verdict::BlockMalformed);
  // Page.navigate over cdp goes through the same function.
  CHECK(Code(Navigate(longBad.c_str()), Origin::Person) == -32602);
  CHECK(Code(Navigate(longOk.c_str()), Origin::Person) == 0);
}

void TestRateLimiter() {
  pbh::RateLimiter l(20, 10);
  for (int i = 0; i < 20; i++) CHECK(l.Allow(0));
  CHECK(!l.Allow(0));
  CHECK(!l.Allow(0.05));   // half a token
  CHECK(l.Allow(0.1));     // one token back
  CHECK(!l.Allow(0.1));
  CHECK(!l.Allow(0.15));
  // The clock going backwards grants nothing, and does not make the later forward step a bigger refill.
  CHECK(!l.Allow(-100));
  CHECK(!l.Allow(0.15));
  CHECK(!l.Allow(0.19));
  CHECK(l.Allow(0.2));
  // Long idle refills to burst only, not beyond.
  for (int i = 0; i < 20; i++) CHECK(l.Allow(1000));
  CHECK(!l.Allow(1000));
  // Steady 10/s.
  pbh::RateLimiter steady(2, 10);
  int allowed = 0;
  for (int i = 0; i < 100; i++) allowed += steady.Allow(i * 0.05) ? 1 : 0;  // 20/s offered for 5 s
  CHECK(allowed >= 50 && allowed <= 53);
  // Non-finite clock values are refused, not trusted.
  pbh::RateLimiter nan(1, 1);
  CHECK(!nan.Allow(std::nan("")));
  CHECK(nan.Allow(0));
}

void TestCdpGate() {
  pbh::RateLimiter l(20, 10);
  pbh::CdpCall eval = Call("Runtime.evaluate");
  eval.has_script = true;
  eval.script_len = 10;
  CHECK(pbh::IsAuditedCdpMethod("Runtime.evaluate"));
  CHECK(pbh::IsAuditedCdpMethod("Runtime.callFunctionOn"));
  CHECK(!pbh::IsAuditedCdpMethod("Runtime.getProperties"));
  CHECK(!pbh::IsAuditedCdpMethod("DOM.getDocument"));
  // A refused call spends no token: policy first.
  pbh::CdpCall session = eval;
  session.has_session = true;
  pbh::CdpCall big = eval;
  big.script_len = pbh::kMaxCdpScript + 1;
  for (int i = 0; i < 30; i++) {
    CHECK(pbh::CdpGate(session, Origin::Agent, l, 0)->code == -32601);
    CHECK(pbh::CdpGate(big, Origin::Agent, l, 0)->code == -32602);
  }
  for (int i = 0; i < 20; i++) CHECK_CTX(!pbh::CdpGate(eval, Origin::Agent, l, 0), std::to_string(i).c_str());
  std::optional<pbh::CdpError> limited = pbh::CdpGate(eval, Origin::Agent, l, 0);
  CHECK(limited && limited->code == -32000 && limited->message == "rate limited");
  pbh::CdpCall fn = Call("Runtime.callFunctionOn");
  CHECK(pbh::CdpGate(fn, Origin::Agent, l, 0) && pbh::CdpGate(fn, Origin::Agent, l, 0)->code == -32000);
  // Other methods are never limited.
  for (int i = 0; i < 50; i++) CHECK(!pbh::CdpGate(Call("DOM.getDocument"), Origin::Agent, l, 0));
  CHECK(!pbh::CdpGate(eval, Origin::Agent, l, 0.1));  // refill
}

void TestPrivatePages() {
  // Private hosts (ADR 0024). A requested nav may reach the host it asked for, redirects on that host included.
  const std::string app = "http://127.0.0.1:3000/", nas = "http://nas.lan/", web = "https://example.com/";
  auto verdict = [](pbh::OriginState& st, bool redirect, const std::string& url, bool same_page = false) {
    Origin o = st.OnNavigationStart(redirect, same_page, url);
    return pbh::ClassifyUrl(url, o, st.allowed());
  };
  const Verdict ok = Verdict::Allow, no = Verdict::BlockLocalNetwork;
  pbh::OriginState p(Origin::Agent);
  p.Request(Origin::Agent, app);
  CHECK(verdict(p, false, app) == ok);
  CHECK(verdict(p, true, "http://localhost:4000/login") == ok);  // loopback aliases, any port
  CHECK(verdict(p, true, nas) == no);                            // another private host
  p.OnCommit(app);
  CHECK(!p.page_key().empty());
  // Page-initiated: the committed page's host only.
  CHECK(verdict(p, false, "http://localhost:3000/next") == ok);
  CHECK(verdict(p, false, nas) == no);
  CHECK(verdict(p, false, web) == ok);
  CHECK(verdict(p, true, app) == no);  // a chain that crossed a public address
  p.OnCommit(web);
  CHECK(p.page_key().empty());
  CHECK(verdict(p, false, app) == no);  // public page -> private
  // A requested public nav never redirects to a private host, not even the committed one.
  p.OnCommit(app);
  p.Request(Origin::Agent, web);
  CHECK(verdict(p, false, web) == ok);
  CHECK(verdict(p, true, app) == no);
  // The requested host is spent on one navigation.
  pbh::OriginState once(Origin::Agent);
  once.Request(Origin::Agent, nas);
  CHECK(verdict(once, false, nas) == ok);
  CHECK(verdict(once, false, nas) == no);  // nothing committed
  // History ops carry no address: the committed host only.
  once.OnCommit(app);
  once.Request(Origin::Agent, nas);
  once.Request(Origin::Agent);
  CHECK(verdict(once, false, nas) == no);
  // Reload of the shown address (a person-loaded page, or a load that failed before committing).
  pbh::OriginState r(Origin::Agent);
  r.RequestReload(Origin::Agent);
  CHECK(verdict(r, false, nas, true) == ok);
  CHECK(r.current() == Origin::Agent);
  CHECK(verdict(r, false, nas, true) == no);  // consumed: a page-initiated navigation to the same URL
  r.RequestReload(Origin::Agent);
  CHECK(verdict(r, false, nas, false) == no);  // not the shown URL
  pbh::OriginState h(Origin::Agent);
  h.Request(Origin::Agent);  // back/forward never get the reload allowance
  CHECK(verdict(h, false, nas, true) == no);
  pbh::OriginState q(Origin::Agent);
  q.RequestReload(Origin::Person);  // a person's reload: the ordinary pending Person
  CHECK(q.pending() && q.OnNavigationStart(false) == Origin::Person);
  // cdp between the request and its navigation keeps the requested host.
  pbh::OriginState k(Origin::Agent);
  k.Request(Origin::Agent, nas);
  k.AgentControl();
  CHECK(verdict(k, false, nas) == ok);

  // Subresources: the page's own private host, from the page itself.
  const std::string key = pbh::PrivateHostKey(app);
  CHECK(pbh::AllowedForInitiator("", key) == key);
  CHECK(pbh::AllowedForInitiator("http://localhost:3000", key) == key);
  for (const char* other : {"https://example.com", "http://nas.lan", "null", "file://"}) {
    CHECK_CTX(pbh::AllowedForInitiator(other, key).empty(), other);
  }
  pbh::RequestChain own(key);
  CHECK(own.Check("ws://127.0.0.1:3001/hmr", Origin::Agent) == ok);
  CHECK(own.Check("data:text/plain,x", Origin::Agent) == ok);
  CHECK(own.Check("http://127.0.0.1:3000/a", Origin::Agent) == ok);
  CHECK(own.Check(nas, Origin::Agent) == no);
  CHECK(own.Check("https://example.com/r", Origin::Agent) == ok);
  CHECK(own.Check(app, Origin::Agent) == no);  // redirected back through a public address
  pbh::RequestChain none("");
  CHECK(none.Check(app, Origin::Agent) == no);
  CHECK(none.Check(app, Origin::Person) == ok);
  // The new document may ask before OnCommit: its own host, from the moment its navigation is allowed.
  pbh::OriginState early(Origin::Agent);
  early.Request(Origin::Agent, app);
  CHECK(verdict(early, false, app) == ok);
  CHECK(early.next_key() == key);
  CHECK(pbh::AllowedForInitiator("http://127.0.0.1:3000", early.page_key(), early.next_key()) == key);
  CHECK(pbh::AllowedForInitiator("https://example.com", early.page_key(), early.next_key()).empty());
  early.OnCommit(app);
  CHECK(early.next_key().empty());
  CHECK(verdict(early, false, nas) == no && early.next_key().empty());  // a refused navigation opens nothing
  // Another navigation starting first never takes the requested host.
  pbh::OriginState race(Origin::Agent);
  race.OnCommit(web);
  race.Request(Origin::Agent, nas);
  CHECK(verdict(race, false, app) == no);
  CHECK(verdict(race, false, nas) == ok);
  // A request that never started a navigation dies with the next commit elsewhere.
  pbh::OriginState stale(Origin::Agent);
  stale.Request(Origin::Agent, nas);
  stale.OnCommit(web);
  CHECK(verdict(stale, false, nas) == no);
  // cdp drops a person's pending address.
  pbh::OriginState typed(Origin::Agent);
  typed.Request(Origin::Person, nas);
  typed.AgentControl();
  CHECK(verdict(typed, false, nas) == no);
  typed.Request(Origin::Person, nas);
  typed.Request(Origin::Agent, app);
  CHECK(verdict(typed, false, app) == ok);
  // A foreign page may not navigate the tab to a private host.
  CHECK(pbh::ForeignMainFrame(app, "https://example.com", Origin::Agent));
  // Chromium names the browser's own navigations "null" (measured CEF 156), as it does opaque (sandboxed) frames.
  CHECK(!pbh::ForeignMainFrame(app, "null", Origin::Agent));
  CHECK(!pbh::ForeignMainFrame(app, "", Origin::Agent));
  CHECK(!pbh::ForeignMainFrame(app, "http://localhost:3000", Origin::Agent));
  CHECK(!pbh::ForeignMainFrame(web, "https://other.example", Origin::Agent));
  CHECK(!pbh::ForeignMainFrame(app, "https://example.com", Origin::Person));
  // nav, cdp Page.navigate and favicons take the same allowance.
  CHECK(pbh::CheckNavigation(app, Origin::Agent, pbh::NavEntry::Nav, key) == ok);
  CHECK(pbh::CheckNavigation(nas, Origin::Agent, pbh::NavEntry::Cdp, key) == no);
  CHECK(pbh::PickFaviconUrl({app + "i.png"}, Origin::Agent, key).has_value());
  CHECK(!pbh::PickFaviconUrl({app + "i.png"}, Origin::Agent).has_value());
  pbh::RateLimiter limiter(20, 10);
  CHECK(!pbh::CdpGate(Navigate(app.c_str()), Origin::Agent, limiter, 0, key));
  CHECK(pbh::CdpGate(Navigate(nas.c_str()), Origin::Agent, limiter, 0, key).has_value());
}

// #537: the daemon's authorized site against the committed main-frame URL.
void TestCdpSite() {
  struct OriginRow {
    const char* url;
    const char* origin;  // nullptr = none
  };
  for (OriginRow r : std::initializer_list<OriginRow>{
           {"https://example.com/a?b#c", "https://example.com:443"},
           {"HTTPS://EXAMPLE.com", "https://example.com:443"},
           {"http://example.com", "http://example.com:80"},
           {"http://example.com:8080/x", "http://example.com:8080"},
           {"https://example.com:443/", "https://example.com:443"},
           {"https://user:pw@example.com/", "https://example.com:443"},
           {"https://a@b@example.com/", "https://example.com:443"},
           {"http://[::1]:8080/x", "http://[::1]:8080"},
           {"http://[::1]/", "http://[::1]:80"},
           {"http://127.0.0.1:3000", "http://127.0.0.1:3000"},
           {"https://xn--bcher-kva.example/", "https://xn--bcher-kva.example:443"},
           {"https://example.com?q", "https://example.com:443"},
           {"https://example.com#f", "https://example.com:443"},
           {"https://example.com:", "https://example.com:443"},
           {"about:blank", nullptr},
           {"", nullptr},
           {"data:text/html,hi", nullptr},
           {"file:///tmp/x", nullptr},
           {"chrome-error://chromewebdata/", nullptr},
           {"ws://example.com", nullptr},
           {"https:example.com", nullptr},
           {"https://", nullptr},
           {"https:///path", nullptr},
           {"https://user@/", nullptr},
           {"https://example.com:abc/", nullptr},
           {"https://example.com:-1/", nullptr},
           {"https://example.com:99999/", nullptr},
           {"http://[::1/", nullptr},
           {"http://[::1]x/", nullptr},
       }) {
    std::optional<std::string> o = pbh::UrlOrigin(r.url);
    if (r.origin) {
      CHECK_CTX(o && *o == r.origin, r.url);
    } else {
      CHECK_CTX(!o, r.url);
    }
  }
  struct SiteRow {
    const char* site;
    const char* committed;
    bool allowed;
  };
  for (SiteRow r : std::initializer_list<SiteRow>{
           {"https://example.com/a", "https://example.com/b?c", true},
           {"https://example.com/", "https://EXAMPLE.com:443/", true},
           {"http://localhost:3000/", "http://localhost:3000/next", true},
           {"", "", true},
           {"", "about:blank", true},
           {"about:blank", "about:blank", true},
           {"https://example.com/", "https://evil.example/", false},    // redirected cross-site
           {"https://example.com/", "https://sub.example.com/", false},  // origin, not site
           {"https://example.com/", "http://example.com/", false},       // scheme
           {"http://localhost:3000/", "http://localhost:3001/", false},  // port
           {"https://example.com/", "about:blank", false},
           {"https://example.com/", "", false},
           {"https://example.com/", "chrome-error://chromewebdata/", false},
           {"https://example.com/", "data:text/html,x", false},
           {"", "https://example.com/", false},
           {"about:blank", "https://example.com/", false},
           {"not a url", "not a url", false},  // unparsable never matches, even itself
           // ADR 0022: every canonical local-file page is one site; a file site never covers a web page or the reverse.
           {"file:///a", "file:///a", true},
           {"file:///tmp/mock/index.html", "file:///tmp/mock/about.html", true},
           {"FILE:///a", "file:///b", true},
           {"file:///a", "https://example.com/", false},
           {"file:///a", "about:blank", false},
           {"file:///a", "", false},
           {"https://example.com/", "file:///a", false},
           {"", "file:///a", false},
           {"file://server/a", "file://server/a", false},
           {"file:/a", "file:///a", false},
           {"file:///a\\b", "file:///a", false},
       }) {
    std::optional<pbh::CdpError> err = pbh::CdpSiteRefusal(r.site, r.committed);
    std::string ctx = std::string(r.site) + " vs " + r.committed;
    CHECK_CTX(r.allowed == !err, ctx.c_str());
    if (err) CHECK_CTX(err->code == -32000 && err->message == "page not on the authorized site", ctx.c_str());
  }
}

void TestOpRanges() {
  auto size = [](pbh::ArgMap m) { return pbh::CreateSizeArgs(m); };
  std::optional<pbh::TabSize> s = size({});
  CHECK(s && s->w == 1000 && s->h == 700);
  s = size({{"w", "1"}, {"h", "16384"}});
  CHECK(s && s->w == 1 && s->h == 16384);
  s = size({{"w", "640"}});
  CHECK(s && s->w == 640 && s->h == 700);
  for (const char* bad : {"0", "16385", "-1", "abc", "", "nan", "1e400", "0.5"}) {
    CHECK_CTX(!size({{"w", bad}}), bad);
    CHECK_CTX(!size({{"h", bad}}), bad);
  }
  CHECK(!pbh::TabLimitReached(15, 0));
  CHECK(pbh::TabLimitReached(16, 0));  // the 17th tab
  CHECK(pbh::TabLimitReached(10, 6));  // closing tabs still count
  CHECK(pbh::TabLimitReached(0, 16));

  auto geo = [](pbh::ArgMap m) { return pbh::GeometryArgsFrom(m, 2); };
  std::optional<pbh::GeometryArgs> g = geo({{"w", "800"}, {"h", "600"}});
  CHECK(g && g->w == 800 && g->h == 600 && g->scale == 2 && !g->has_origin && !g->has_below);
  g = geo({{"w", "800"}, {"h", "600"}, {"scale", "1"}, {"x", "-1000000"}, {"y", "1000000"}, {"below", "42"}});
  CHECK(g && g->scale == 1 && g->has_origin && g->x == -1000000 && g->y == 1000000 && g->has_below && g->below == 42);
  CHECK(geo({{"w", "800"}, {"h", "600"}, {"scale", "4"}}));
  CHECK(!geo({{"w", "800"}}));                                        // h required
  CHECK(!geo({{"h", "600"}}));                                        // w required
  CHECK(!geo({{"w", "0"}, {"h", "600"}}));
  CHECK(!geo({{"w", "800"}, {"h", "16385"}}));
  CHECK(!geo({{"w", "800"}, {"h", "600"}, {"scale", "0.99"}}));
  CHECK(!geo({{"w", "800"}, {"h", "600"}, {"scale", "4.01"}}));
  CHECK(!geo({{"w", "800"}, {"h", "600"}, {"x", "1"}}));             // x without y
  CHECK(!geo({{"w", "800"}, {"h", "600"}, {"y", "1"}}));
  CHECK(!geo({{"w", "800"}, {"h", "600"}, {"x", "1000001"}, {"y", "0"}}));
  CHECK(!geo({{"w", "800"}, {"h", "600"}, {"x", "0"}, {"y", "-1000001"}}));
  CHECK(!geo({{"w", "800"}, {"h", "600"}, {"below", "x"}}));

  CHECK(pbh::ZoomArg({{"level", "0"}}) == 0.0);
  CHECK(pbh::ZoomArg({{"level", "10"}}) == 10.0);
  CHECK(pbh::ZoomArg({{"level", "-10"}}) == -10.0);
  CHECK(!pbh::ZoomArg({{"level", "10.01"}}));
  CHECK(!pbh::ZoomArg({{"level", "-11"}}));
  CHECK(!pbh::ZoomArg({}));
  CHECK(!pbh::ZoomArg({{"level", "big"}}));

  auto cast = [](pbh::ArgMap m) { return pbh::CastArgsFrom(m, 4e6); };
  std::optional<pbh::CastArgs> c = cast({});
  // Default 4096x4096 budget is scaled into the 4096x2304 encoder area (aspect kept, even).
  CHECK(c && c->bitrate == 4e6 && c->maxw * c->maxh <= 4096.0 * 2304.0 &&
        static_cast<int>(c->maxw) % 2 == 0 && c->maxw == c->maxh);
  c = cast({{"maxw", "1280"}, {"maxh", "800"}, {"bitrate", "100000"}});
  CHECK(c && c->maxw == 1280 && c->maxh == 800 && c->bitrate == 1e5);
  c = cast({{"maxw", "4096"}, {"maxh", "2304"}, {"bitrate", "100000000"}});
  CHECK(c && c->maxw == 4096 && c->maxh == 2304 && c->bitrate == 1e8);
  for (auto bad : std::vector<pbh::ArgMap>{{{"maxw", "0"}}, {{"maxh", "4097"}}, {{"bitrate", "99999"}}, {{"bitrate", "1e9"}},
                                            {{"maxw", "wide"}}}) {
    CHECK_CTX(!cast(bad), bad.begin()->first.c_str());
  }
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

  for (const char* e : {"dialog", "popup", "nav.blocked", "cdp", "text", "cursor", "status", "title", "url", "loading", "favicon", "history"}) {
    CHECK_CTX(pbh::EventLimiter::RuleFor(e).has_value(), e);
  }
  for (const char* e : {"ready", "ctx", "tab.crashed", "download.cancelled", "key.unhandled", "events.dropped"}) {
    CHECK_CTX(!pbh::EventLimiter::RuleFor(e).has_value(), e);
  }
  // Emit's answer after a refusal: coalesced kinds are held (sent later), the rest dropped (native ones answered by
  // policy); an unlimited event is never refused, so it reads dropped here.
  for (const char* e : {"text", "cursor", "status", "title", "url", "loading", "favicon", "history"}) CHECK_CTX(pbh::EventLimiter::RefusedButHeld(e), e);
  for (const char* e : {"menu", "file", "permission", "dialog", "popup", "nav.blocked", "cdp", "ready", "bogus"}) {
    CHECK_CTX(!pbh::EventLimiter::RefusedButHeld(e), e);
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

void TestInputPolicy() {
  using pbh::ArgMap;
  auto key = [](ArgMap a) {
    a.emplace("type", "key");
    a.emplace("phase", "down");
    return pbh::ParseKey(a);
  };
  // Allowed code families.
  for (unsigned c : {0x00u, 0x0Cu, 0x24u, 0x30u, 0x31u, 0x32u, 0x33u, 0x35u, 0x41u, 0x5Cu, 0x73u, 0x74u, 0x75u, 0x77u,
                     0x79u, 0x7Bu, 0x7Eu, 0x7Au, 0x78u, 0x63u, 0x76u, 0x60u, 0x61u, 0x62u, 0x64u, 0x65u, 0x6Du, 0x67u,
                     0x6Fu, 0x7Cu, 0x7Du, 0x50u}) {
    CHECK_CTX(key({{"code", std::to_string(c)}}).has_value(), std::to_string(c).c_str());
    CHECK(pbh::IsAllowedKeyCode(static_cast<uint16_t>(c)) && pbh::ShouldEmitKeyUnhandled(static_cast<uint16_t>(c)));
  }
  for (unsigned c : {0x34u, 0x3Fu, 0x40u, 0x5Du, 0x69u, 0x6Au, 0x6Eu, 0x72u, 0x7Fu, 0xFFu, 0xFFFFu}) {
    CHECK_CTX(!key({{"code", std::to_string(c)}}).has_value(), std::to_string(c).c_str());
    CHECK(!pbh::IsAllowedKeyCode(static_cast<uint16_t>(c)) && !pbh::ShouldEmitKeyUnhandled(static_cast<uint16_t>(c)));
  }
  // Modifier keys (#373): right ⌘ 0x36, ⌘ 0x37, ⇧ 0x38, Caps Lock 0x39, ⌥ 0x3A, ⌃ 0x3B, right ⇧ ⌥ ⌃ 0x3C-0x3E (not Fn
  // 0x3F). Down iff its bit is in mods (Chromium's flagsChanged rule); never chars, repeat, calls or key.unhandled.
  const std::pair<unsigned, unsigned> modifierKeys[] = {{0x36, 8}, {0x37, 8}, {0x38, 1}, {0x39, 16}, {0x3A, 4},
                                                        {0x3B, 2}, {0x3C, 1}, {0x3D, 4}, {0x3E, 2}};
  for (auto [c, bit] : modifierKeys) {
    std::string code = std::to_string(c), with = std::to_string(bit | 2), without = std::to_string(31 & ~bit);
    CHECK_CTX(pbh::IsAllowedKeyCode(static_cast<uint16_t>(c)) && !pbh::ShouldEmitKeyUnhandled(static_cast<uint16_t>(c)),
              code.c_str());
    CHECK(pbh::ModifierKeyBit(static_cast<uint16_t>(c)) == bit);
    auto down = key({{"code", code}, {"mods", with}});
    CHECK_CTX(down && down->down && down->code == c && down->mods == (bit | 2), code.c_str());
    auto up = pbh::ParseKey({{"type", "key"}, {"phase", "up"}, {"code", code}, {"mods", without}});
    CHECK_CTX(up && !up->down && up->mods == (31 & ~bit), code.c_str());
    CHECK_CTX(!key({{"code", code}, {"mods", without}}), code.c_str());  // a down without its bit
    CHECK_CTX(!pbh::ParseKey({{"type", "key"}, {"phase", "up"}, {"code", code}, {"mods", with}}), code.c_str());
    CHECK_CTX(!key({{"code", code}, {"mods", with}, {"chars", "a"}}), code.c_str());
    CHECK_CTX(!key({{"code", code}, {"mods", with}, {"charsIgnoring", "a"}}), code.c_str());
    CHECK_CTX(!key({{"code", code}, {"mods", with}, {"repeat", "true"}}), code.c_str());
    CHECK_CTX(!key({{"code", code}, {"mods", with}, {"calls", "[]"}}), code.c_str());
  }
  CHECK(pbh::ModifierKeyBit(0x3F) == 0 && pbh::ModifierKeyBit(0) == 0 && pbh::ModifierKeyBit(0x35) == 0);
  CHECK(!key({{"code", "65536"}}) && !key({{"code", "-1"}}) && !key({{"code", ""}}) && !key({{"code", "0x24"}}));
  CHECK(!key({{"code", "1_0"}}) && !key({}) && !key({{"code", " 5"}}));
  auto k = key({{"code", "36"}, {"chars", "\r"}, {"mods", "9"}, {"repeat", "true"}});
  CHECK(k && k->down && k->code == 36 && k->chars == "\r" && k->mods == 9 && k->repeat);
  CHECK(pbh::ParseKey({{"phase", "up"}, {"code", "0"}})->down == false);
  CHECK(!pbh::ParseKey({{"phase", "hold"}, {"code", "0"}}));
  CHECK(!pbh::ParseKey({{"type", "key"}, {"code", "0"}}));  // no phase
  CHECK(!key({{"code", "0"}, {"bogus", "1"}}));
  CHECK(key({{"code", "0"}, {"calls", std::string(500, 'x')}}));  // `calls` is validated elsewhere
  // chars
  CHECK(key({{"code", "0"}, {"chars", std::string(16, 'a')}}));
  CHECK(!key({{"code", "0"}, {"chars", std::string(17, 'a')}}));
  CHECK(!key({{"code", "0"}, {"charsIgnoring", std::string(17, 'a')}}));
  CHECK(key({{"code", "0"}, {"chars", "\xC3\xA9\xF0\x9F\x99\x82"}}));
  CHECK(!key({{"code", "0"}, {"chars", "\xED\xA0\x80"}}));  // lone surrogate
  CHECK(!key({{"code", "0"}, {"chars", "\xC0\x80"}}));      // overlong
  CHECK(!key({{"code", "0"}, {"chars", "\xC3"}}));           // truncated
  CHECK(!key({{"code", "0"}, {"chars", "\x01"}}) && !key({{"code", "0"}, {"charsIgnoring", "\x1b"}}));
  CHECK(!key({{"code", "0"}, {"chars", std::string("a\0b", 3)}}));
  CHECK(!key({{"code", "0"}, {"chars", "\xC2\x85"}}));  // C1 control
  CHECK(!key({{"code", "0"}, {"chars", "\n"}}));
  CHECK(!key({{"code", "0"}, {"charsIgnoring", "\xEF\x9C\x80"}}));   // U+F700 with a letter code
  CHECK(key({{"code", "123"}, {"charsIgnoring", "\xEF\x9C\x80"}}));  // U+F700 with left arrow
  CHECK(key({{"code", "48"}, {"chars", "\t"}}) && key({{"code", "51"}, {"chars", "\x7f"}}));
  CHECK(!key({{"code", "0"}, {"chars", "\xEF\x9C\x80"}}));  // U+F700 with a letter code
  CHECK(key({{"code", "126"}, {"chars", "\xEF\x9C\x80"}}));  // U+F700 with up arrow
  CHECK(key({{"code", "122"}, {"chars", "\xEF\x9C\x84"}}));  // F1
  CHECK(!key({{"code", "36"}, {"chars", "\xEF\xA3\xBF"}}));  // U+F8FF with return
  CHECK(key({{"code", "0"}, {"chars", "\xEF\x9B\xBF"}}));    // U+F6FF is outside the function range
  // mods / repeat
  CHECK(key({{"code", "0"}, {"mods", "31"}}) && key({{"code", "0"}, {"mods", "0"}}));  // 16 = Caps Lock on (#373)
  CHECK(!key({{"code", "0"}, {"mods", "32"}}) && !key({{"code", "0"}, {"mods", "-1"}}) && !key({{"code", "0"}, {"mods", "a"}}));
  CHECK(!key({{"code", "0"}, {"repeat", "yes"}}) && !key({{"code", "0"}, {"repeat", "1"}}));
  CHECK(!key({{"code", "0"}, {"mods", std::string(65, '1')}}));

  // Mouse.
  auto mouse = [](ArgMap a, double w = 800, double h = 600) {
    a.emplace("type", "mouse");
    a.emplace("phase", "down");
    return pbh::ParseMouse(a, w, h);
  };
  auto m = mouse({{"x", "10.5"}, {"y", "20"}, {"button", "right"}, {"clicks", "2"}, {"mods", "4"}});
  CHECK(m && m->x == 10.5 && m->y == 20 && m->button == pbh::MouseButton::Right && m->clicks == 2 && m->mods == 4);
  CHECK(m->phase == pbh::MousePhase::Down);
  m = mouse({{"x", "0"}, {"y", "0"}});
  CHECK(m && m->x == 0 && m->y == 0 && m->clicks == 1 && m->button == pbh::MouseButton::Left);
  m = mouse({{"x", "800"}, {"y", "600"}});
  CHECK(m && m->x == 800 && m->y == 600);
  m = mouse({{"x", "-5"}, {"y", "-0.001"}});
  CHECK(m && m->x == 0 && m->y == 0);
  m = mouse({{"x", "800.5"}, {"y", "1e9"}});
  CHECK(m && m->x == 800 && m->y == 600);
  for (const char* bad : {"NaN", "nan", "Infinity", "inf", "-Infinity", "1e400", "", "1_0", "0x10", " 1", "1 ", "abc"}) {
    CHECK_CTX(!mouse({{"x", bad}, {"y", "1"}}), bad);
    CHECK_CTX(!mouse({{"x", "1"}, {"y", bad}}), bad);
  }
  CHECK(!mouse({{"x", "1"}}) && !mouse({{"y", "1"}}));
  CHECK(!mouse({{"x", std::string(65, '1')}, {"y", "1"}}));
  CHECK(!mouse({{"x", "1"}, {"y", "1"}, {"clicks", "0"}}) && !mouse({{"x", "1"}, {"y", "1"}, {"clicks", "4"}}));
  CHECK(!mouse({{"x", "1"}, {"y", "1"}, {"clicks", "1.5"}}) && !mouse({{"x", "1"}, {"y", "1"}, {"clicks", ""}}));
  CHECK(!mouse({{"x", "1"}, {"y", "1"}, {"clicks", "3"}, {"mods", "32"}}));
  CHECK(mouse({{"x", "1"}, {"y", "1"}, {"mods", "16"}})->mods == 16);  // Caps Lock on
  CHECK(mouse({{"x", "1"}, {"y", "1"}, {"clicks", "3"}}));
  CHECK(mouse({{"x", "1"}, {"y", "1"}, {"button", "left"}}) && mouse({{"x", "1"}, {"y", "1"}, {"button", "other"}}));
  CHECK(!mouse({{"x", "1"}, {"y", "1"}, {"button", "middle"}}));
  m = mouse({{"x", "-0"}, {"y", "-0.0"}});
  CHECK(m && !std::signbit(m->x) && !std::signbit(m->y));
  CHECK(!mouse({{"x", "1"}, {"y", "1"}, {"extra", "1"}}));
  CHECK(!pbh::ParseMouse({{"x", "1"}, {"y", "1"}, {"phase", "enter"}}, 8, 6));
  CHECK(!pbh::ParseMouse({{"x", "1"}, {"y", "1"}}, 8, 6));
  CHECK(!pbh::ParseMouse({{"x", "1"}, {"y", "1"}, {"phase", "move"}}, NAN, 6));
  CHECK(pbh::ParseMouse({{"x", "1"}, {"y", "1"}, {"phase", "drag"}}, 8, 6)->phase == pbh::MousePhase::Drag);
  CHECK(pbh::ParseMouse({{"x", "1"}, {"y", "1"}, {"phase", "up"}}, 8, 6)->phase == pbh::MousePhase::Up);
  CHECK(pbh::ParseMouse({{"x", "1"}, {"y", "1"}, {"phase", "move"}}, 8, 6)->phase == pbh::MousePhase::Move);

  // Scroll.
  auto scroll = [](ArgMap a, double w = 800, double h = 600) {
    a.emplace("type", "scroll");
    return pbh::ParseScroll(a, w, h);
  };
  auto s = scroll({{"x", "5"}, {"y", "6"}, {"dx", "-3.5"}, {"dy", "40"}, {"precise", "true"}, {"momentum", "change"},
                   {"phase", "cancel"}, {"mods", "2"}});
  CHECK(s && s->x == 5 && s->y == 6 && s->dx == -3.5 && s->dy == 40 && s->precise && s->mods == 2);
  CHECK(s->momentum == pbh::ScrollMomentum::Change && s->phase == pbh::ScrollPhase::Cancel);
  s = scroll({{"x", "5"}, {"y", "6"}});
  CHECK(s && s->dx == 0 && s->dy == 0 && !s->precise && s->momentum == pbh::ScrollMomentum::None &&
        s->phase == pbh::ScrollPhase::None);
  s = scroll({{"x", "5"}, {"y", "6"}, {"dx", "1e9"}, {"dy", "-1e9"}});
  CHECK(s && s->dx == 10000 && s->dy == -10000);
  s = scroll({{"x", "-5"}, {"y", "9999"}});
  CHECK(s && s->x == 0 && s->y == 600);
  for (const char* bad : {"NaN", "Infinity", "1e400", "", "1_0"}) {
    CHECK_CTX(!scroll({{"x", "1"}, {"y", "1"}, {"dx", bad}}), bad);
    CHECK_CTX(!scroll({{"x", "1"}, {"y", "1"}, {"dy", bad}}), bad);
    CHECK_CTX(!scroll({{"x", bad}, {"y", "1"}}), bad);
  }
  for (const char* mom : {"none", "begin", "change", "end"}) CHECK(scroll({{"x", "1"}, {"y", "1"}, {"momentum", mom}}));
  for (const char* ph : {"none", "begin", "change", "end", "cancel"}) CHECK(scroll({{"x", "1"}, {"y", "1"}, {"phase", ph}}));
  CHECK(!scroll({{"x", "1"}, {"y", "1"}, {"momentum", "cancel"}}) && !scroll({{"x", "1"}, {"y", "1"}, {"phase", "may"}}));
  CHECK(!scroll({{"x", "1"}, {"y", "1"}, {"precise", "1"}}) && !scroll({{"x", "1"}, {"y", "1"}, {"mods", "99"}}));
  CHECK(!scroll({{"x", "1"}}) && !scroll({{"x", "1"}, {"y", "1"}, {"calls", "[]"}}));
  CHECK(!scroll({{"x", "1"}, {"y", "1"}, {"dx", std::string(65, '1')}}));

  // Magnify (#345): phase + x + y + magnification required, mods optional; -0.99 <= magnification <= 10 (Chromium
  // applies 1+m: m <= -1 = zero/negative zoom factor) refused past, never clamped; magnification plain decimal only (Swift `BrowserHostInput.decimal`).
  auto magnify = [](ArgMap a, double w = 800, double h = 600) {
    a.emplace("type", "magnify");
    return pbh::ParseMagnify(a, w, h);
  };
  auto g = magnify({{"phase", "change"}, {"x", "5"}, {"y", "6"}, {"magnification", "-0.5"}, {"mods", "2"}});
  CHECK(g && g->x == 5 && g->y == 6 && g->magnification == -0.5 && g->mods == 2 &&
        g->phase == pbh::MagnifyPhase::Change);
  g = magnify({{"phase", "begin"}, {"x", "10.5"}, {"y", "3"}, {"magnification", "0.01"}});
  CHECK(g && g->x == 10.5 && g->y == 3 && g->magnification == 0.01 && g->mods == 0 &&
        g->phase == pbh::MagnifyPhase::Begin);
  CHECK(magnify({{"phase", "end"}, {"x", "1"}, {"y", "1"}, {"magnification", "0"}})->phase == pbh::MagnifyPhase::End);
  CHECK(magnify({{"phase", "cancel"}, {"x", "1"}, {"y", "1"}, {"magnification", "0"}})->phase ==
        pbh::MagnifyPhase::Cancel);
  g = magnify({{"phase", "change"}, {"x", "-5"}, {"y", "9999"}, {"magnification", "0.1"}});
  CHECK(g && g->x == 0 && g->y == 600);
  g = magnify({{"phase", "change"}, {"x", "800.5"}, {"y", "1e9"}, {"magnification", "0.1"}});
  CHECK(g && g->x == 800 && g->y == 600);
  for (const char* ok : {"10", "10.0", "0", "-0", "0.05", "1.25", "9.9999", "-0.99", "-0.5", "-0.9899"}) {
    CHECK_CTX(magnify({{"phase", "change"}, {"x", "1"}, {"y", "1"}, {"magnification", ok}}), ok);
  }
  CHECK(pbh::kMinMagnification == -0.99 && pbh::kMaxMagnification == 10);
  g = magnify({{"phase", "change"}, {"x", "1"}, {"y", "1"}, {"magnification", "-0"}});
  CHECK(g && g->magnification == 0 && !std::signbit(g->magnification));
  for (const char* bad : {"10.0001", "-10.0001", "-10", "-1", "-1.0", "-0.9901", "-0.991", "-5", "11", "100", "NaN", "nan", "Infinity", "inf", "-Infinity", "1e400",
                          "1e-1", "1E0", "05", "00.5", "-05", "+0.5", ".5", "5.", "-", "", "1_0", "0x1", " 1", "1 ",
                          "1..2", "--1", "abc"}) {
    CHECK_CTX(!magnify({{"phase", "change"}, {"x", "1"}, {"y", "1"}, {"magnification", bad}}), bad);
  }
  for (const char* bad : {"NaN", "Infinity", "1e400", "", "1_0"}) {
    CHECK_CTX(!magnify({{"phase", "change"}, {"x", bad}, {"y", "1"}, {"magnification", "0"}}), bad);
    CHECK_CTX(!magnify({{"phase", "change"}, {"x", "1"}, {"y", bad}, {"magnification", "0"}}), bad);
  }
  CHECK(!magnify({{"phase", "change"}, {"x", "1"}, {"y", "1"}, {"magnification", std::string(65, '1')}}));
  CHECK(!magnify({{"phase", "changed"}, {"x", "1"}, {"y", "1"}, {"magnification", "0"}}));
  CHECK(!magnify({{"phase", "none"}, {"x", "1"}, {"y", "1"}, {"magnification", "0"}}));
  CHECK(!magnify({{"phase", ""}, {"x", "1"}, {"y", "1"}, {"magnification", "0"}}));
  CHECK(!magnify({{"x", "1"}, {"y", "1"}, {"magnification", "0"}}));  // no phase
  CHECK(!magnify({{"phase", "change"}, {"x", "1"}, {"y", "1"}}));     // no magnification
  CHECK(!magnify({{"phase", "change"}, {"y", "1"}, {"magnification", "0"}}));
  CHECK(!magnify({{"phase", "change"}, {"x", "1"}, {"magnification", "0"}}));
  CHECK(!magnify({{"phase", "change"}, {"x", "1"}, {"y", "1"}, {"magnification", "0"}, {"mods", "32"}}));
  CHECK(!magnify({{"phase", "change"}, {"x", "1"}, {"y", "1"}, {"magnification", "0"}, {"mods", "-1"}}));
  CHECK(magnify({{"phase", "change"}, {"x", "1"}, {"y", "1"}, {"magnification", "0"}, {"mods", "31"}})->mods == 31);
  CHECK(!magnify({{"phase", "change"}, {"x", "1"}, {"y", "1"}, {"magnification", "0"}, {"calls", "[]"}}));
  CHECK(!magnify({{"phase", "change"}, {"x", "1"}, {"y", "1"}, {"magnification", "0"}, {"bogus", "1"}}));
  CHECK(!magnify({{"phase", "change"}, {"x", "1"}, {"y", "1"}, {"magnification", "0"}, {"dx", "1"}}));
  CHECK(!pbh::ParseMagnify({{"type", "magnify"}, {"phase", "change"}, {"x", "1"}, {"y", "1"}, {"magnification", "0"}},
                           NAN, 6));
}

class FakeSwitchTarget : public pbh::SwitchTarget {
 public:
  bool Has(const std::string& n) const override { return m.count(n) != 0; }
  std::string Value(const std::string& n) const override {
    auto it = m.find(n);
    return it == m.end() ? std::string() : it->second;
  }
  void Append(const std::string& n) override { m[n]; }
  void AppendValue(const std::string& n, const std::string& v) override { m[n] = v; }
  std::map<std::string, std::string> m;
};

bool HasToken(const std::string& list, const std::string& token) {
  size_t pos = 0;
  while (pos <= list.size()) {
    size_t end = list.find(',', pos);
    if (end == std::string::npos) end = list.size();
    if (list.substr(pos, end - pos) == token) return true;
    pos = end + 1;
  }
  return false;
}

void TestLaunchSwitches() {
  FakeSwitchTarget t;
  pbh::ApplyLaunchSwitches(t);
  for (const auto& rule : pbh::RequiredFlagSwitches()) {
    CHECK_CTX(t.Has(rule.name), (std::string("missing --") + rule.name + " (" + rule.purpose + ")").c_str());
  }
  const std::vector<std::string> expected = {
      "disable-backgrounding-occluded-windows", "disable-renderer-backgrounding", "disable-background-timer-throttling",
      "use-mock-keychain", "disable-notifications", "disable-background-networking", "disable-component-update"};
  for (const auto& name : expected) {
    bool found = false;
    std::string purpose;
    for (const auto& rule : pbh::RequiredFlagSwitches()) {
      if (name == rule.name) {
        found = true;
        purpose = rule.purpose;
      }
    }
    CHECK_CTX(found, ("switch --" + name + " is no longer applied (" + purpose + ")").c_str());
  }
  CHECK(pbh::RequiredFlagSwitches().size() == expected.size());
  const std::string features = t.Value("disable-features");
  const std::vector<std::string> required = {"AsyncDns", "MediaRouter", "DialMediaRouteProvider", "CastMediaRouteProvider",
                                             "OptimizationHints", "NetworkTimeServiceQuerying", "AimEnabled",
                                             "AimServerEligibilityEnabled", "AimServerRequestOnStartupEnabled",
                                             "AimEligibilityComponentExtension", "PreconnectToSearch"};
  for (const auto& f : required) {
    CHECK_CTX(HasToken(features, f), ("disable-features lacks " + f).c_str());
  }
  CHECK(t.Value("component-updater") == pbh::kComponentUpdaterValue);

  // An existing value is kept first and every feature is appended, with no stray comma.
  FakeSwitchTarget prev;
  prev.m["disable-features"] = "Foo";
  prev.m["component-updater"] = "x";
  pbh::ApplyLaunchSwitches(prev);
  const std::string merged = prev.Value("disable-features");
  CHECK_CTX(merged.rfind("Foo,", 0) == 0, ("Foo must stay first: " + merged).c_str());
  CHECK_CTX(!merged.empty() && merged.back() != ',', ("trailing comma: " + merged).c_str());
  CHECK_CTX(merged.find(",,") == std::string::npos, ("empty token: " + merged).c_str());
  for (const auto& f : required) {
    CHECK_CTX(HasToken(merged, f), ("merged disable-features lacks " + f + ": " + merged).c_str());
  }
  CHECK(prev.Value("component-updater") == "x");

  // An empty existing value gives exactly the plain list.
  FakeSwitchTarget empty;
  empty.m["disable-features"] = "";
  pbh::ApplyLaunchSwitches(empty);
  std::string plain;
  for (const auto& f : pbh::DisabledFeatures()) plain += (plain.empty() ? "" : ",") + f;
  CHECK_CTX(empty.Value("disable-features") == plain, ("empty existing: " + empty.Value("disable-features")).c_str());

  pbh::ApplyLaunchSwitches(t);
  for (const auto& rule : pbh::RequiredFlagSwitches()) CHECK_CTX(t.Has(rule.name), (std::string("lost --") + rule.name).c_str());

  // #343: sandbox-off / out-of-sandbox switches are refused (main.mm exit 64), in every spelling Chromium accepts.
  const std::vector<std::string> forbidden = {"no-sandbox", "disable-gpu-sandbox", "disable-setuid-sandbox",
                                              "single-process", "in-process-gpu", "renderer-cmd-prefix",
                                              "utility-cmd-prefix", "gpu-launcher", "browser-subprocess-path"};
  CHECK(pbh::ForbiddenSwitches() == forbidden);
  CHECK_CTX(pbh::FirstForbiddenSwitch(t).empty(), "applied launch switches hold a forbidden one");
  struct ArgRow {
    std::vector<const char*> args;
    const char* expected;
  };
  const std::vector<ArgRow> rows = {
      {{"--socket", "/s", "--profile", "/p", "--token-fd", "3"}, ""},
      {{"--log-net-log=/x"}, ""},
      {{"--no-sandbox"}, "no-sandbox"},
      {{"-no-sandbox"}, "no-sandbox"},
      {{"--no-sandbox=1"}, "no-sandbox"},
      {{"--log-net-log=/x", "--disable-gpu-sandbox"}, "disable-gpu-sandbox"},
      {{"--disable-setuid-sandbox"}, "disable-setuid-sandbox"},
      {{"--single-process"}, "single-process"},
      {{"--in-process-gpu"}, "in-process-gpu"},
      {{"--renderer-cmd-prefix=/bin/sh -c"}, "renderer-cmd-prefix"},
      {{"--utility-cmd-prefix=x"}, "utility-cmd-prefix"},
      {{"--gpu-launcher=x"}, "gpu-launcher"},
      {{"--browser-subprocess-path=/tmp/x"}, "browser-subprocess-path"},
      {{"--no-sandboxing"}, ""},           // a different switch, not a prefix match
      {{"--No-Sandbox"}, ""},              // POSIX switches are case-sensitive
      {{"no-sandbox", "/x/--no-sandbox"}, ""},  // positional arguments
      {{"--", "--no-sandbox"}, ""},        // after "--" nothing is a switch
      {{"-"}, ""},
      {{"--"}, ""},
  };
  for (const auto& row : rows) {
    std::vector<const char*> argv = {"host"};
    argv.insert(argv.end(), row.args.begin(), row.args.end());
    const std::string got = pbh::FirstForbiddenArg(static_cast<int>(argv.size()), argv.data());
    std::string ctx = "args:";
    for (const char* a : row.args) ctx += std::string(" ") + a;
    CHECK_CTX(got == row.expected, (ctx + " -> '" + got + "'").c_str());
  }
  CHECK(pbh::FirstForbiddenArg(0, nullptr).empty());
  for (const auto& name : forbidden) {
    FakeSwitchTarget with;
    with.m[name] = "";
    CHECK_CTX(pbh::FirstForbiddenSwitch(with) == name, ("parsed --" + name + " not found").c_str());
  }
}

void TestActivityCounter() {
  int begins = 0;
  int ends = 0;
  pbh::ActivityCounter c([&] { ++begins; }, [&] { ++ends; });
  const char* held = "App Nap activity must be held while a browser is live";
  CHECK_CTX(!c.Held() && c.Live() == 0, "no activity before any browser");
  CHECK_CTX(!c.Removed() && ends == 0 && c.Live() == 0, "Removed at 0 is ignored: no end, no underflow");
  c.Added();
  CHECK_CTX(begins == 1 && c.Held() && c.Live() == 1, held);
  c.Added();
  CHECK_CTX(begins == 1 && c.Live() == 2 && c.Held(), "begin only on the 0 to 1 transition");
  CHECK_CTX(!c.Removed() && ends == 0 && c.Live() == 1 && c.Held(), "no end while a browser is still live");
  CHECK_CTX(c.Removed() && ends == 1 && c.Live() == 0 && !c.Held(), "end once on the 1 to 0 transition, and Removed reports it");
  CHECK_CTX(!c.Removed() && ends == 1 && c.Live() == 0, "extra Removed after release does nothing");
  c.Added();
  CHECK_CTX(begins == 2 && c.Held(), "re-add after release begins the activity again");
  CHECK_CTX(c.Removed() && ends == 2, "second release ends it again");
}

std::vector<uint64_t> Ids(const std::vector<pbh::NativePending>& v) {
  std::vector<uint64_t> out;
  for (const pbh::NativePending& p : v) out.push_back(p.id);
  return out;
}

void TestNativeUiBroker() {
  using K = pbh::NativeKind;
  pbh::NativeUiBroker b;
  double t = 100;
  // No viewer: policy at once, no id spent.
  pbh::NativeBegin r = b.Begin("t1", K::Menu, t);
  CHECK(!r.send && r.id == 0 && r.superseded.empty());
  CHECK(b.SetViewer("t1", true).empty());
  CHECK(b.ViewerAttached("t1") && !b.ViewerAttached("t2"));
  r = b.Begin("t1", K::Menu, t);
  CHECK(r.send && r.id == 1);
  // A second menu (context or select) supersedes the open one.
  pbh::NativeBegin r2 = b.Begin("t1", K::Menu, t);
  CHECK(r2.send && r2.id == 2 && Ids(r2.superseded) == std::vector<uint64_t>{1});
  CHECK(!b.Take("t1", 1));
  // One file chooser and one permission request per tab: a page cannot stack prompts.
  pbh::NativeBegin f = b.Begin("t1", K::File, t);
  CHECK(f.send && f.id == 3);
  CHECK(!b.Begin("t1", K::File, t).send);
  pbh::NativeBegin p = b.Begin("t1", K::Permission, t);
  CHECK(p.send && p.id == 4);
  CHECK(!b.Begin("t1", K::Permission, t).send);
  CHECK(b.pending_count() == 3);
  // Answers: another tab's id, unknown, duplicate.
  CHECK(!b.Take("t2", 3) && !b.Peek("t2", 3));
  CHECK(b.Peek("t1", 3) && b.Peek("t1", 3)->kind == K::File && b.pending_count() == 3);
  CHECK(!b.Take("t1", 99));
  CHECK(b.Take("t1", 3).has_value());
  CHECK(!b.Take("t1", 3));
  CHECK(b.Begin("t1", K::File, t).id == 5);
  // Detach cancels the tab's requests only; ids keep growing.
  b.SetViewer("t2", true);
  CHECK(b.Begin("t2", K::Permission, t).id == 6);
  CHECK(Ids(b.SetViewer("t1", false)) == (std::vector<uint64_t>{2, 4, 5}));
  CHECK(!b.ViewerAttached("t1") && b.pending_count() == 1);
  CHECK(b.SetViewer("t1", false).empty());
  CHECK(!b.Begin("t1", K::Menu, t).send);
  b.SetViewer("t1", true);
  CHECK(b.Begin("t1", K::Menu, t).id == 7);
  // Expiry at begin + timeout; late answers ignored.
  CHECK(b.NextDeadline() == t + pbh::kNativeDeadline);
  CHECK(b.Expire(t + 59.9).empty());
  CHECK(Ids(b.Expire(t + 60)) == (std::vector<uint64_t>{6, 7}));
  CHECK(!b.Take("t1", 7) && b.NextDeadline() < 0);
  // Renderer crash: requests go, the viewer stays. Tab close: both go.
  CHECK(b.Begin("t1", K::Menu, t + 61).id == 8);
  CHECK(Ids(b.CancelTab("t1")) == std::vector<uint64_t>{8} && b.ViewerAttached("t1"));
  CHECK(b.Begin("t1", K::File, t + 61).id == 9);
  CHECK(Ids(b.TabClosed("t1")) == std::vector<uint64_t>{9} && !b.ViewerAttached("t1"));
  // Daemon gone: every tab.
  b.SetViewer("a", true);
  b.SetViewer("b", true);
  b.Begin("a", K::Menu, t);
  b.Begin("b", K::File, t);
  CHECK(Ids(b.Disconnect()) == (std::vector<uint64_t>{10, 11}));
  CHECK(!b.ViewerAttached("a") && !b.ViewerAttached("b") && !b.ViewerAttached("t2") && b.pending_count() == 0);
  // Host-wide cap.
  for (int i = 0; i < static_cast<int>(pbh::kMaxNativePending); i++) {
    std::string tab = "c" + std::to_string(i);
    b.SetViewer(tab, true);
    CHECK(b.Begin(tab, K::Menu, t).send);
  }
  b.SetViewer("x", true);
  CHECK(!b.Begin("x", K::Menu, t).send);
  CHECK(!b.Begin("x", K::Menu, t, true).send && !b.Holding());  // a holding Begin is refused at the cap too
  // At the cap a menu on a tab with an open menu supersedes it first, which frees the slot: it is sent, the count holds.
  pbh::NativeBegin atcap = b.Begin("c0", K::Menu, t);
  CHECK(atcap.send && atcap.superseded.size() == 1 && b.pending_count() == pbh::kMaxNativePending);
  CHECK(!b.Begin("x", K::Menu, t).send);
  // Test seam: a shorter timeout.
  pbh::NativeUiBroker quick(3);
  quick.SetViewer("q", true);
  quick.Begin("q", K::Permission, 10);
  CHECK(quick.NextDeadline() == 13 && Ids(quick.Expire(13)) == std::vector<uint64_t>{1});
  CHECK(quick.timeout() == 3 && b.timeout() == pbh::kNativeDeadline);
}

// <select> holds a nested run loop (amendments 13-14): one hold per host; a second holding Begin on any tab is policy
// and supersedes nothing; every way a request ends frees the hold.
void TestNativeUiBrokerHolds() {
  using K = pbh::NativeKind;
  pbh::NativeUiBroker h;
  double t = 100;
  CHECK(!h.Holding());
  CHECK(!h.Begin("a", K::Menu, t, true).send && !h.Holding());  // no viewer: policy, nothing held
  h.SetViewer("a", true);
  h.SetViewer("b", true);
  pbh::NativeBegin s1 = h.Begin("a", K::Menu, t, true);
  CHECK(s1.send && s1.id == 1 && h.Holding());
  pbh::NativeBegin again = h.Begin("a", K::Menu, t, true);  // same tab: no nesting, the held one stays
  CHECK(!again.send && again.id == 0 && again.superseded.empty() && h.Peek("a", 1));
  CHECK(!h.Begin("b", K::Menu, t, true).send && h.Peek("a", 1));  // another tab: refused too
  // Non-holding requests keep working while one is held; a context menu on another tab leaves the hold alone.
  pbh::NativeBegin c = h.Begin("b", K::Menu, t);
  CHECK(c.send && c.id == 2 && c.superseded.empty() && h.Holding());
  CHECK(h.Begin("a", K::File, t).id == 3 && h.Holding());
  // A context menu on the held tab supersedes the held <select> (its loop ends).
  pbh::NativeBegin c2 = h.Begin("a", K::Menu, t);
  CHECK(c2.send && c2.id == 4 && Ids(c2.superseded) == std::vector<uint64_t>{1} && !h.Holding());
  // A holding Begin supersedes the tab's open context menu like any menu.
  pbh::NativeBegin s2 = h.Begin("a", K::Menu, t, true);
  CHECK(s2.id == 5 && Ids(s2.superseded) == std::vector<uint64_t>{4} && h.Holding());
  // Only the select/menu kind may hold: any other kind is policy, no state change.
  size_t before = h.pending_count();
  CHECK(!h.Begin("b", K::File, t, true).send && !h.Begin("b", K::Permission, t, true).send);
  CHECK(h.pending_count() == before && h.Holding() && h.Peek("a", 5));
  // Answer, detach, crash, close, expiry, disconnect: each frees the hold.
  CHECK(h.Take("a", 5) && !h.Holding());
  CHECK(h.Begin("a", K::Menu, t, true).id == 6);
  h.SetViewer("a", false);
  CHECK(!h.Holding());
  h.SetViewer("a", true);
  CHECK(h.Begin("a", K::Menu, t, true).id == 7);
  h.CancelTab("a");
  CHECK(!h.Holding() && h.ViewerAttached("a"));
  CHECK(h.Begin("a", K::Menu, t, true).id == 8);
  h.TabClosed("a");
  CHECK(!h.Holding());
  h.SetViewer("a", true);
  CHECK(h.Begin("a", K::Menu, t + 1, true).id == 9);
  CHECK(Ids(h.Expire(t + 1 + pbh::kNativeDeadline)) == (std::vector<uint64_t>{2, 9}) && !h.Holding());
  CHECK(h.Begin("b", K::Menu, t, true).id == 10 && h.Holding());
  CHECK(Ids(h.Disconnect()) == std::vector<uint64_t>{10} && !h.Holding());
}

void TestSelectHold() {
  using E = pbh::HoldExit;
  pbh::SelectHold h;
  CHECK(!h.held() && !h.End(7, 1));
  CHECK(h.Check(0, true) == E::Spin && h.choice() == -1);  // never started: nothing to end
  CHECK(!h.Start(0, 100, 65) && !h.held());                // runner 0 is "none"
  CHECK(h.Start(7, 100, 65) && h.held() && h.runner() == 7);
  CHECK(!h.Start(8, 100, 65) && h.runner() == 7);  // never nest
  CHECK(h.Check(150, true) == E::Spin && h.choice() == -1);
  CHECK(!h.End(8, 2) && h.Check(150, true) == E::Spin);  // another runner: ignored
  CHECK(h.Check(150, false) == E::ViewGone);             // tab view left its window (DoClose)
  CHECK(h.Check(165, true) == E::Overdue && h.choice() == -1);
  CHECK(h.End(7, 2) && !h.End(7, 3));  // the first end wins
  CHECK(h.Check(150, true) == E::Chosen && h.choice() == 2);
  CHECK(h.Check(150, false) == E::Chosen);  // an answer beats a view that left meanwhile
  h.EndAll();
  CHECK(h.Check(150, true) == E::Quit && h.choice() == -1);  // quit: nothing chosen
  h.Finish();
  CHECK(!h.held() && h.runner() == 0 && !h.End(7, 1));
  CHECK(h.Start(9, 200, 65) && h.Check(200, true) == E::Spin);  // a quit before this Start does not leak into it
  CHECK(h.End(9, -1) && h.Check(201, true) == E::Cancelled && h.choice() == -1);
  h.Finish();
  CHECK(h.Start(10, 0, 3) && h.Check(2.99, true) == E::Spin && h.Check(3, true) == E::Overdue);
  h.EndAll();
  h.Finish();
  CHECK(h.Start(11, 0, 3) && h.Check(0, true) == E::Spin);
  CHECK(std::string(pbh::HoldExitName(E::Chosen)) == "chosen" && std::string(pbh::HoldExitName(E::ViewGone)) == "view-gone");
}

void TestForeignWindows() {
  CHECK(pbh::ForeignWindowEndFor("RenderWidgetPopupWindow") == pbh::ForeignWindowEnd::EscapePopup);
  CHECK(pbh::ForeignWindowEndFor("NSColorPanel") == pbh::ForeignWindowEnd::OrderOut);
  CHECK(pbh::ForeignWindowEndFor("") == pbh::ForeignWindowEnd::OrderOut);
  CHECK(pbh::ForeignWindowEndFor("RenderWidgetPopupWindowX") == pbh::ForeignWindowEnd::OrderOut);  // exact name only
  // Select hook (#344 review): the method present = always installed (Chromium's own NSMenu never runs); a missing or
  // non-object `_menu` ivar = installed in policy mode (every popup returns at once, nothing chosen); only a missing
  // class/method installs nothing.
  using SM = pbh::SelectHookMode;
  CHECK(pbh::ClassifySelectHook(true, true, "@\"NSMenu\"") == SM::Full);
  CHECK(pbh::ClassifySelectHook(true, true, "@") == SM::Full);
  CHECK(pbh::ClassifySelectHook(true, true, nullptr) == SM::PolicyOnly);
  CHECK(pbh::ClassifySelectHook(true, true, "") == SM::PolicyOnly);
  CHECK(pbh::ClassifySelectHook(true, true, "i") == SM::PolicyOnly);
  CHECK(pbh::ClassifySelectHook(true, true, "^@") == SM::PolicyOnly);
  CHECK(pbh::ClassifySelectHook(true, false, "@") == SM::NotInstalled);
  CHECK(pbh::ClassifySelectHook(false, false, nullptr) == SM::NotInstalled);
  CHECK(std::string(pbh::SelectHookModeName(SM::Full)) == "full" && std::string(pbh::SelectHookModeName(SM::PolicyOnly)) == "policy-only" &&
        std::string(pbh::SelectHookModeName(SM::NotInstalled)) == "not-installed");
}

void TestNativeMenus() {
  using T = pbh::RawMenuType;
  CHECK(pbh::StripMnemonic("&Back") == "Back");
  CHECK(pbh::StripMnemonic("Save && Quit") == "Save & Quit");
  CHECK(pbh::StripMnemonic("a&") == "a");
  CHECK(pbh::StripMnemonic("").empty());
  std::vector<pbh::RawMenuItem> raw = {
      {T::Separator, -1, "", true, true, false},  // leading: dropped
      {T::Command, 100, "&Back", true, false, false},
      {T::Command, 101, "Hidden", false, true, false},  // hidden: dropped
      {T::Separator, -1, "", true, true, false},
      {T::Separator, -1, "", true, true, false},  // doubled: one kept
      {T::Submenu, 102, "Spelling", true, true, false},  // submenu: skipped
      {T::Check, 103, "Spell check", true, true, true},
      {T::Command, pbh::kMenuIdPrint, "&Print...", true, true, false},
      {T::Command, pbh::kMenuIdViewSource, "View Source", true, true, false},
      {T::Radio, 104, "R&adio", true, true, false},
      {T::Other, 105, "?", true, true, false},
      {T::Separator, -1, "", true, true, false},  // trailing: trimmed
  };
  std::vector<pbh::MenuItem> items = pbh::FlattenContextMenu(raw);
  CHECK(items.size() == 4);
  CHECK(items[0].cmd == 100 && items[0].title == "Back" && !items[0].enabled && !items[0].sep);
  CHECK(items[1].sep && items[1].title.empty());
  CHECK(items[2].cmd == 103 && items[2].checked && items[2].enabled);
  CHECK(items[3].cmd == 104 && items[3].title == "Radio");
  CHECK(pbh::IsRemovedMenuCommand(131) && pbh::IsRemovedMenuCommand(132) && !pbh::IsRemovedMenuCommand(100));
  CHECK(pbh::FlattenContextMenu({{T::Separator, -1, "", true, true, false}}).empty());
  std::vector<pbh::RawMenuItem> many;
  for (int i = 0; i < 600; i++) many.push_back({T::Command, i, std::string(400, 'x'), true, true, false});
  std::vector<pbh::MenuItem> capped = pbh::FlattenContextMenu(many);
  CHECK(capped.size() == pbh::kMaxMenuItems && capped[0].title.size() <= pbh::kMaxMenuTitle + 3);
  // MenuChoice: an enabled command only; -1, separator, disabled, out of range = cancel.
  CHECK(pbh::MenuChoice(items, 2) == std::optional<int>(103));
  CHECK(!pbh::MenuChoice(items, -1) && !pbh::MenuChoice(items, 0) && !pbh::MenuChoice(items, 1));
  CHECK(!pbh::MenuChoice(items, 4) && !pbh::MenuChoice(items, -2));
  // <select>: index-aligned with the popup's menu (nothing dropped), cmd = index, mnemonics kept, hidden = disabled.
  std::vector<pbh::RawMenuItem> sel = {
      {T::Command, 0, "alpha", true, true, true},
      {T::Command, 1, "group", true, false, false},
      {T::Separator, 2, "", true, true, false},
      {T::Command, 3, "a&b", false, true, false},
  };
  items = pbh::SelectMenuItems(sel);
  CHECK(items.size() == 4 && items[0].checked && !items[1].enabled && items[2].sep);
  CHECK(items[3].title == "a&b" && items[3].cmd == 3 && !items[3].enabled);
  CHECK(pbh::MenuChoice(items, 0) == std::optional<int>(0));
  CHECK(!pbh::MenuChoice(items, 1) && !pbh::MenuChoice(items, 2) && !pbh::MenuChoice(items, 3));
}

void TestNativeFiles() {
  using V = std::vector<std::string>;
  CHECK(pbh::NormalizeExtensions({".png", "image/jpeg"}, {"", ".jpg;.jpeg"}) == (V{"png", "jpg", "jpeg"}));
  CHECK(pbh::NormalizeExtensions({".PNG", ".png"}, {"", ""}) == V{"png"});
  CHECK(pbh::NormalizeExtensions({"image/*"}, {".png;.gif;*.webp; .bmp "}) == (V{"png", "gif", "webp", "bmp"}));
  CHECK(pbh::NormalizeExtensions({".tar.gz"}, {""}) == V{"tar.gz"});
  // A filter that can't be expressed as extensions widens to any file (never a wrong subset).
  CHECK(pbh::NormalizeExtensions({"text/x-unknown"}, {""}).empty());
  CHECK(pbh::NormalizeExtensions({".png", "text/x-unknown"}, {"", ""}).empty());
  CHECK(pbh::NormalizeExtensions({".png", ".p/g"}, {"", ""}).empty());
  CHECK(pbh::NormalizeExtensions({".png"}, {}) == V{"png"});
  CHECK(pbh::NormalizeExtensions({}, {}).empty());
  std::string joined;
  for (int i = 0; i < 70; i++) joined += (i ? ";." : ".") + std::string("e") + std::to_string(i);
  CHECK(pbh::NormalizeExtensions({"x/y"}, {joined}).empty());
  CHECK(pbh::NormalizeExtensions({".abcdefghijklmnopq"}, {""}).empty());  // 17 chars: not an extension
  CHECK(pbh::DefaultFileName("/Users/me/Downloads/report.pdf") == "report.pdf");
  CHECK(pbh::DefaultFileName("report.pdf") == "report.pdf");
  CHECK(pbh::DefaultFileName("/Users/me/").empty() && pbh::DefaultFileName("").empty());
  CHECK(pbh::DefaultFileName("/a/" + std::string(300, 'n')).size() <= pbh::kMaxFileName + 3);
  CHECK(std::string(pbh::FileModeName(pbh::FileMode::Open)) == "open" &&
        std::string(pbh::FileModeName(pbh::FileMode::Multiple)) == "multiple" &&
        std::string(pbh::FileModeName(pbh::FileMode::Folder)) == "folder" &&
        std::string(pbh::FileModeName(pbh::FileMode::Save)) == "save");
}

void TestNativePermissions() {
  using V = std::vector<std::string>;
  CHECK(pbh::PromptPermissionKinds(0).empty());
  CHECK(pbh::PromptPermissionKinds((1u << 2) | (1u << 12)) == (V{"camera", "microphone"}));
  CHECK(pbh::PromptPermissionKinds(1u << 8) == V{"geolocation"});
  CHECK(pbh::PromptPermissionKinds(1u << 7) == V{"local-fonts"});
  CHECK(pbh::PromptPermissionKinds((1u << 5) | (1u << 20)) == (V{"top-level-storage-access", "storage-access"}));
  CHECK(pbh::PromptPermissionKinds(1u << 5) == V{"top-level-storage-access"});
  CHECK(pbh::PromptPermissionKinds(1u << 31) == V{"other"});
  CHECK(pbh::PromptPermissionKinds((1u << 30) | (1u << 31) | (1u << 15)) == (V{"notifications", "other"}));
  CHECK(pbh::MediaPermissionKinds(1) == V{"microphone"});
  CHECK(pbh::MediaPermissionKinds(3) == (V{"microphone", "camera"}));
  CHECK(pbh::MediaPermissionKinds(12) == (V{"screen-audio", "screen"}));
  CHECK(pbh::MediaPermissionKinds(16) == V{"other"});
  CHECK(pbh::MediaPermissionKinds(0).empty());
}

bool Meets(const pbh::NativeRect& a, const pbh::NativeRect& b) {
  return a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h;
}

void TestNativeGeometry() {
  std::vector<pbh::NativeRect> screens = {{0, 0, 1512, 982}, {-1920, 200, 1920, 1080}};
  pbh::NativeRect f = pbh::ParkedFrame(screens, 800, 600);
  CHECK(f.w == 800 && f.h == 600);
  for (const pbh::NativeRect& s : screens) CHECK(!Meets(f, s));
  CHECK(f.x >= 1512 + pbh::kParkGap && f.y + f.h <= -pbh::kParkGap);
  CHECK(std::fabs(f.x) <= 1e6 && std::fabs(f.y) <= 1e6);
  pbh::NativeRect none = pbh::ParkedFrame({}, 10, 20);
  CHECK(none.w == 10 && none.h == 20 && none.x == pbh::kParkGap && none.y == -20 - pbh::kParkGap);
  pbh::NativeRect r = pbh::FlipToTopLeft({20, 500, 160, 22}, 700);
  CHECK(r.x == 20 && r.y == 178 && r.w == 160 && r.h == 22);
}

// Link items of a context menu (#1228): prepended for a link, Open only for a URL a tab can load, Copy only unclipped.
void TestLinkMenu() {
  using pbh::MenuItem;
  std::vector<MenuItem> base = {{100, "Back", true, false, false}, {-1, "", false, false, true}, {103, "Reload", true, false, false}};
  CHECK(pbh::WithLinkItems(base, "").size() == base.size());  // not a link: unchanged
  std::vector<MenuItem> m = pbh::WithLinkItems(base, "https://a.example/x");
  CHECK(m.size() == 6);
  CHECK(m[0].cmd == pbh::kMenuIdOpenLinkNewTab && m[0].title == "Open Link in New Tab" && m[0].enabled && m[0].copy.empty());
  CHECK(m[1].cmd == pbh::kMenuIdCopyLink && m[1].title == "Copy Link" && m[1].enabled && m[1].copy == "https://a.example/x");
  CHECK(m[2].sep && m[3].cmd == 100 && m[5].cmd == 103);
  // Nothing else on the menu: no trailing separator.
  m = pbh::WithLinkItems({}, "http://a.example/");
  CHECK(m.size() == 2 && !m[1].sep);
  // file: and HTTP in any case open; other schemes are copy-only.
  CHECK(pbh::WithLinkItems({}, "file:///tmp/a.html")[0].cmd == pbh::kMenuIdOpenLinkNewTab);
  CHECK(pbh::WithLinkItems({}, "HTTPS://a.example/")[0].cmd == pbh::kMenuIdOpenLinkNewTab);
  for (const char* link : {"mailto:a@b.example", "javascript:alert(1)", "data:text/html,x", "blob:https://a.example/u"}) {
    m = pbh::WithLinkItems({}, link);
    CHECK(m.size() == 1 && m[0].cmd == pbh::kMenuIdCopyLink && m[0].copy == link);
  }
  // A link past kMaxMenuCopy (a big data: URL) gets no link items: never a clipped copy, and the menu stays under the
  // daemon's 1 MiB items cap (past it the whole menu would be refused). At the limit it is kept.
  CHECK(pbh::kMaxMenuCopy == 65536);
  std::string atLimit = "data:text/plain," + std::string(pbh::kMaxMenuCopy - 16, 'x');
  CHECK(atLimit.size() == pbh::kMaxMenuCopy && pbh::WithLinkItems(base, atLimit)[0].copy == atLimit);
  CHECK(pbh::WithLinkItems(base, atLimit + "x").size() == base.size());
  CHECK(pbh::WithLinkItems(base, "https://a.example/" + std::string(pbh::kMaxUrlLength, 'x')).size() == base.size());
  // The cap holds: the page's own items are cut, never the link items.
  std::vector<MenuItem> many(pbh::kMaxMenuItems, MenuItem{1, "x", true, false, false});
  m = pbh::WithLinkItems(many, "https://a.example/");
  CHECK(m.size() == pbh::kMaxMenuItems && m[0].cmd == pbh::kMenuIdOpenLinkNewTab && m[2].sep && !m.back().sep);
  // A choice of a link item is the host's own (never Chromium's model).
  CHECK(pbh::IsLinkMenuCommand(pbh::kMenuIdOpenLinkNewTab) && pbh::IsLinkMenuCommand(pbh::kMenuIdCopyLink));
  CHECK(!pbh::IsLinkMenuCommand(100) && !pbh::IsLinkMenuCommand(pbh::kMenuIdPrint));
  // Chromium's own entries can't collide with ours: flattening keeps an item with our id as is.
  CHECK(pbh::kMenuIdOpenLinkNewTab == 26500 && pbh::kMenuIdCopyLink == 26501);
}

// Where a page's link open goes (#1228): CEF cef_window_open_disposition_t -> new tab (foreground/background) or here.
void TestLinkOpen() {
  using L = pbh::LinkOpen;
  CHECK(pbh::LinkOpenFor(pbh::kWodNewBackgroundTab) == L::Background);  // middle click, Cmd-click
  CHECK(pbh::LinkOpenFor(pbh::kWodNewForegroundTab) == L::Foreground);  // Shift-Cmd-click
  CHECK(pbh::LinkOpenFor(pbh::kWodNewWindow) == L::Foreground);         // Shift-click
  CHECK(pbh::LinkOpenFor(pbh::kWodNewPopup) == L::Foreground);
  for (int d : {0, 1, 2, 7, 8, 9, 10, 11, 12, 13, -1, 99}) CHECK(pbh::LinkOpenFor(d) == L::Here);
  // popup{url, gesture, origin[, blocked][, background]}: one shape for every path that opens a new tab.
  pbh::StringMap p = pbh::PopupEventData("https://a.example/", pbh::Origin::Person, "", true, false);
  CHECK(p == (pbh::StringMap{{"url", "https://a.example/"}, {"gesture", "true"}, {"origin", "person"}}));
  p = pbh::PopupEventData("https://a.example/", pbh::Origin::Agent, "", false, true);
  CHECK(p == (pbh::StringMap{{"url", "https://a.example/"}, {"gesture", "false"}, {"origin", "agent"}, {"background", "true"}}));
  // Classified with the opener's origin and allowance: a local address is the person's, blocked for an agent page
  // unless it is the allowed private host.
  CHECK(!pbh::PopupEventData("http://192.168.1.2/", pbh::Origin::Person, "", true, true).count("blocked"));
  CHECK(pbh::PopupEventData("http://192.168.1.2/", pbh::Origin::Agent, "", true, true).at("blocked") == "local-network");
  CHECK(!pbh::PopupEventData("http://192.168.1.2/", pbh::Origin::Agent, "192.168.1.2", true, false).count("blocked"));
  CHECK(pbh::PopupEventData("http://169.254.169.254/", pbh::Origin::Person, "", true, false).at("blocked") == "link-local");
  CHECK(pbh::PopupEventData("https://a.example/" + std::string(pbh::kMaxUrlLength, 'x'), pbh::Origin::Person, "", true, false)
            .at("url").size() <= pbh::kMaxUrlLength + 3);
}

void TestNativeEvents() {
  std::vector<pbh::MenuItem> items = {{100, "Back", true, false, false}, {-1, "", false, false, true}, {7, "a\"b", false, true, false}};
  CHECK(pbh::MenuItemsJson(items) ==
        R"([{"cmd":100,"title":"Back","enabled":true,"checked":false,"sep":false},)"
        R"({"cmd":-1,"title":"","enabled":false,"checked":false,"sep":true},)"
        R"({"cmd":7,"title":"a\"b","enabled":false,"checked":true,"sep":false}])");
  CHECK(pbh::MenuItemsJson({}) == "[]");
  // `copy` (#1228): only on an item that has it; the viewer puts it on its own pasteboard.
  CHECK(pbh::MenuItemsJson({{pbh::kMenuIdCopyLink, "Copy Link", true, false, false, "https://a.example/\"q"}}) ==
        R"([{"cmd":26501,"title":"Copy Link","enabled":true,"checked":false,"sep":false,"copy":"https://a.example/\"q"}])");
  CHECK(pbh::StringsJson({"png", "a\"b"}) == R"(["png","a\"b"])");
  CHECK(pbh::StringsJson({}) == "[]");
  // Byte-identical to BrowserHostProtocolTests.hostFormattedNativeEventDecodes (keep in sync).
  CHECK(pbh::FormatEvent("menu", "t1", pbh::ContextMenuEvent(7, 10, 20, {{100, "Back", true, false, false}})) ==
        R"({"event":"menu","tab":"t1","data":{"id":"7","items":"[{\"cmd\":100,\"title\":\"Back\",\"enabled\":true,)"
        R"(\"checked\":false,\"sep\":false}]","kind":"context","x":"10","y":"20"}})");
  pbh::NativeArgs sel = pbh::SelectMenuEvent(8, {20, 21.5, 160, 22}, 13, 1, items);
  CHECK(sel.at("kind") == "select" && sel.at("id") == "8" && sel.at("x") == "20" && sel.at("y") == "21.5");
  CHECK(sel.at("w") == "160" && sel.at("h") == "22" && sel.at("font") == "13" && sel.at("selected") == "1");
  CHECK(sel.at("items") == pbh::MenuItemsJson(items));
  sel = pbh::SelectMenuEvent(8, {0, 0, 1, 1}, 0, 5, items);  // unknown font, selection out of range
  CHECK(!sel.count("font") && !sel.count("selected"));
  CHECK(!pbh::SelectMenuEvent(8, {0, 0, 1, 1}, 0, -1, items).count("selected"));
  CHECK(pbh::FileEvent(9, pbh::FileMode::Save, "Save as", "a.txt", {"txt"}) ==
        (pbh::NativeArgs{{"id", "9"}, {"mode", "save"}, {"title", "Save as"}, {"default", "a.txt"}, {"exts", R"(["txt"])"}}));
  CHECK(pbh::FileEvent(9, pbh::FileMode::Open, "", "", {}) == (pbh::NativeArgs{{"id", "9"}, {"mode", "open"}, {"exts", "[]"}}));
  // The default goes out as a file name only, never a directory of this Mac (DefaultFileName applied inside).
  CHECK(pbh::FileEvent(9, pbh::FileMode::Save, "", "/Users/me/Secret/report.pdf", {}).at("default") == "report.pdf");
  CHECK(pbh::FileEvent(9, pbh::FileMode::Save, "", "/Users/me/", {}).count("default") == 0);
  // Open/multiple/folder: the default path is a directory (measured: the home folder): never sent.
  for (pbh::FileMode m : {pbh::FileMode::Open, pbh::FileMode::Multiple, pbh::FileMode::Folder}) {
    CHECK(pbh::FileEvent(9, m, "", "/Users/me", {}).count("default") == 0);
  }
  CHECK(pbh::FileEvent(9, pbh::FileMode::Save, "", "/a/" + std::string(300, 'n'), {}).at("default").size() <= pbh::kMaxFileName + 3);
  CHECK(pbh::FileEvent(9, pbh::FileMode::Open, std::string(400, 't'), "", {}).at("title").size() <= pbh::kMaxMenuTitle + 3);
  CHECK(pbh::PermissionEvent(10, "http://127.0.0.1:8000", {"camera"}) ==
        (pbh::NativeArgs{{"id", "10"}, {"origin", "http://127.0.0.1:8000"}, {"kinds", R"(["camera"])"}}));
  CHECK(pbh::CancelledEvent(11) == (pbh::NativeArgs{{"id", "11"}}));
}

void TestNativeAnswers() {
  using K = pbh::NativeKind;
  using M = pbh::FileMode;
  auto menu = [](const pbh::NativeArgs& a) { return pbh::ParseNativeAnswer(K::Menu, M::Open, 3, a); };
  CHECK(menu({{"id", "4"}, {"index", "2"}})->index == 2);
  CHECK(menu({{"id", "4"}, {"index", "0"}})->index == 0);
  CHECK(menu({{"id", "4"}, {"index", "-1"}})->index == -1);
  for (const char* bad : {"3", "-2", "02", "+1", "1.0", "", " 1", "9999999999", "-0"}) {
    CHECK_CTX(!menu({{"id", "4"}, {"index", bad}}), bad);
  }
  CHECK(!menu({{"id", "4"}}));
  CHECK(!menu({{"index", "1"}}));                                  // no id
  CHECK(!menu({{"id", "4"}, {"index", "1"}, {"allow", "true"}}));  // extra field
  CHECK(!menu({{"id", "4"}, {"allow", "true"}}));                  // another kind's field
  auto file = [](M m, const std::string& paths) {
    return pbh::ParseNativeAnswer(K::File, m, 0, {{"id", "4"}, {"paths", paths}});
  };
  CHECK(file(M::Open, "[]")->paths.empty());
  CHECK(file(M::Open, R"(["/tmp/a b.png"])")->paths == std::vector<std::string>{"/tmp/a b.png"});
  CHECK(!file(M::Open, R"(["/a","/b"])"));
  CHECK(!file(M::Folder, R"(["/a","/b"])") && !file(M::Save, R"(["/a","/b"])"));
  CHECK(file(M::Multiple, R"(["/a","/b"])")->paths.size() == 2);
  CHECK(file(M::Folder, R"(["/Users/me/dir"])").has_value() && file(M::Save, R"(["/Users/me/new.txt"])").has_value());
  for (const char* bad : {R"(["relative"])", R"([""])", "[\"/a\\u0000b\"]", "[1]", "nope", R"(["/a"],)"}) {
    CHECK_CTX(!file(M::Multiple, bad), bad);
  }
  CHECK(!file(M::Multiple, "[\"/" + std::string(pbh::kMaxFilePath, 'a') + "\"]"));
  std::string many = "[";
  for (size_t i = 0; i <= pbh::kMaxFilePaths; i++) many += std::string(i ? "," : "") + "\"/f\"";
  CHECK(!file(M::Multiple, many + "]"));
  auto perm = [](const char* v) { return pbh::ParseNativeAnswer(K::Permission, M::Open, 0, {{"id", "4"}, {"allow", v}}); };
  CHECK(perm("true")->allow && !perm("false")->allow);
  CHECK(!perm("yes") && !perm("TRUE") && !perm(""));
  // dismiss: every kind, exactly {id, dismiss:"true"} (the daemon's/viewer's automatic refusal; permission DISMISS).
  for (K k : {K::Menu, K::File, K::Permission}) {
    auto d = pbh::ParseNativeAnswer(k, M::Multiple, 3, {{"id", "4"}, {"dismiss", "true"}});
    CHECK(d && d->dismiss && !d->allow && d->index == -1 && d->paths.empty());
    for (const char* bad : {"false", "TRUE", "1", ""}) {
      CHECK_CTX(!pbh::ParseNativeAnswer(k, M::Multiple, 3, {{"id", "4"}, {"dismiss", bad}}), bad);
    }
    CHECK(!pbh::ParseNativeAnswer(k, M::Multiple, 3, {{"dismiss", "true"}}));  // no id
  }
  CHECK(!menu({{"id", "4"}, {"dismiss", "true"}, {"index", "-1"}}));  // a second key
  CHECK(!pbh::ParseNativeAnswer(K::Permission, M::Open, 0, {{"id", "4"}, {"dismiss", "true"}, {"allow", "false"}}));
  CHECK(!file(M::Open, "[]")->dismiss && !perm("false")->dismiss);
  CHECK(pbh::NativeIdArg({{"id", "1"}}) == std::optional<uint64_t>(1));
  CHECK(pbh::NativeIdArg({{"id", "9223372036854775807"}}).has_value());
  for (const char* bad : {"0", "-1", "01", "x", "", "9223372036854775808", "1 "}) CHECK_CTX(!pbh::NativeIdArg({{"id", bad}}), bad);
  CHECK(!pbh::NativeIdArg({}));
  CHECK(pbh::ViewerArg({{"attached", "true"}}) == std::optional<bool>(true));
  CHECK(pbh::ViewerArg({{"attached", "false"}}) == std::optional<bool>(false));
  CHECK(!pbh::ViewerArg({{"attached", "1"}}) && !pbh::ViewerArg({}) && !pbh::ViewerArg({{"attached", "true"}, {"x", "1"}}));
}

// The daemon's dismiss line (Swift `BrowserHostProtocolTests.dismissAnswerLineMatchesTheHost`: keep in sync).
void TestNativeAnswerLines() {
  pbh::Request r;
  CHECK(pbh::ParseRequest(R"({"id":5,"op":"answer","tab":"t1","args":{"id":"7","dismiss":"true"}})", &r));
  CHECK(r.id == 5 && r.op == "answer" && r.tab == "t1");
  CHECK(pbh::NativeIdArg(r.args) == std::optional<uint64_t>(7));
  auto a = pbh::ParseNativeAnswer(pbh::NativeKind::Permission, pbh::FileMode::Open, 0, r.args);
  CHECK(a && a->dismiss);
}

// KERN_PROCARGS2 layout: native int argc, exec path, `pad` NULs, NUL-terminated strings (argv, then env).
std::string ProcArgsBuffer(int argc, const std::string& exec, const std::vector<std::string>& strings, size_t pad = 3) {
  std::string b(reinterpret_cast<const char*>(&argc), sizeof argc);
  b += exec;
  b.append(pad, '\0');
  for (const auto& s : strings) b += s + std::string(1, '\0');
  return b;
}

// A /bin/sh child blocked reading its stdin pipe, `args` after its $0. *in = the pipe's write end (close = exit).
// Returns only once the shell runs its script: macOS /bin/sh is a shim that re-execs bash, and KERN_PROCARGS2 fails
// (EIO) during that exec, so the argv would be unreadable (#506). The script writes a byte on stdout first.
pid_t SpawnBlockedShell(const std::vector<std::string>& args, int* in) {
  int fds[2], ready[2];
  if (pipe(fds) != 0) return -1;
  if (pipe(ready) != 0) {
    close(fds[0]);
    close(fds[1]);
    return -1;
  }
  posix_spawn_file_actions_t fa;
  posix_spawn_file_actions_init(&fa);
  posix_spawn_file_actions_adddup2(&fa, fds[0], 0);
  posix_spawn_file_actions_adddup2(&fa, ready[1], 1);
  posix_spawn_file_actions_addclose(&fa, fds[1]);
  posix_spawn_file_actions_addclose(&fa, ready[0]);
  posix_spawn_file_actions_addclose(&fa, ready[1]);
  std::vector<std::string> all = {"/bin/sh", "-c", "echo; read x", "sh"};
  all.insert(all.end(), args.begin(), args.end());
  std::vector<char*> argv;
  for (auto& a : all) argv.push_back(a.data());
  argv.push_back(nullptr);
  char* envp[] = {nullptr};
  pid_t pid = -1;
  if (posix_spawn(&pid, "/bin/sh", &fa, nullptr, argv.data(), envp) != 0) pid = -1;
  posix_spawn_file_actions_destroy(&fa);
  close(fds[0]);
  close(ready[1]);
  char c;
  if (pid > 0) {
    while (read(ready[0], &c, 1) < 0 && errno == EINTR) {
    }  // EOF (child died) also returns
  }
  close(ready[0]);
  *in = fds[1];
  return pid;
}

bool HasPid(const std::vector<pid_t>& v, pid_t p) {
  for (pid_t x : v) {
    if (x == p) return true;
  }
  return false;
}

void TestShutdownChildren() {
  using V = std::vector<std::string>;
  // ParseProcArgs: argv only (env after it ignored), any padding; short/malformed buffers -> empty.
  CHECK((pbh::ParseProcArgs(ProcArgsBuffer(2, "/x/Helper", {"/x/Helper", "--type=utility", "HOME=/h"})) ==
         V{"/x/Helper", "--type=utility"}));
  CHECK((pbh::ParseProcArgs(ProcArgsBuffer(1, "/a", {"a"}, 1)) == V{"a"}));  // only the path's own NUL
  CHECK(pbh::ParseProcArgs("").empty());
  CHECK(pbh::ParseProcArgs("ab").empty());  // shorter than argc
  CHECK(pbh::ParseProcArgs(ProcArgsBuffer(0, "/a", {"a"})).empty());
  CHECK(pbh::ParseProcArgs(ProcArgsBuffer(-1, "/a", {"a"})).empty());
  CHECK(pbh::ParseProcArgs(ProcArgsBuffer(4097, "/a", {"a"})).empty());
  CHECK(pbh::ParseProcArgs(ProcArgsBuffer(3, "/a", {"a", "b"})).empty());  // fewer strings than argc
  CHECK(pbh::ParseProcArgs(ProcArgsBuffer(1, "/a", {}) + "abc").empty());   // last string without its NUL
  CHECK(pbh::ParseProcArgs(ProcArgsBuffer(1, "/exec-without-nul", {}, 0)).empty());

  // IsNetworkServiceProcess: both switches exactly, never argv[0], never a longer sub-type.
  const std::string net = pbh::kNetworkServiceSubType;
  CHECK(pbh::IsNetworkServiceProcess({"/h", "--type=utility", net, "--lang=en"}));
  CHECK(pbh::IsNetworkServiceProcess({"/h", net, "--type=utility"}));
  CHECK(!pbh::IsNetworkServiceProcess({"/h", net}));
  CHECK(!pbh::IsNetworkServiceProcess({"/h", "--type=renderer", net}));
  CHECK(!pbh::IsNetworkServiceProcess({"/h", "--type=utility", "--utility-sub-type=storage.mojom.StorageService"}));
  CHECK(!pbh::IsNetworkServiceProcess({"/h", "--type=utility", net + "X"}));
  CHECK(!pbh::IsNetworkServiceProcess({net, "--type=utility"}));
  CHECK(!pbh::IsNetworkServiceProcess({}));

  // NetworkServiceChildren: real children by argv; the storage decoy and a reaped child are never listed.
  int net_in = -1, other_in = -1;
  pid_t net_pid = SpawnBlockedShell({"--type=utility", net}, &net_in);
  pid_t other_pid = SpawnBlockedShell({"--type=utility", "--utility-sub-type=storage.mojom.StorageService"}, &other_in);
  CHECK(net_pid > 0 && other_pid > 0);
  std::vector<pid_t> found = pbh::NetworkServiceChildren();
  CHECK_CTX(HasPid(found, net_pid), ("network child " + std::to_string(net_pid) + " not listed").c_str());
  CHECK(!HasPid(found, other_pid));
  close(net_in);
  close(other_in);
  int st;
  waitpid(net_pid, &st, 0);
  waitpid(other_pid, &st, 0);
  CHECK(!HasPid(pbh::NetworkServiceChildren(), net_pid));
}

void TestStallWatch() {
  using K = pbh::StallWatch::Report::Kind;
  pbh::StallWatch w(1.0, 5.0);
  CHECK(w.Check(100).kind == K::None);  // no beat yet: nothing to watch
  w.Beat(10);
  CHECK(w.Check(10.5).kind == K::None);
  CHECK(w.Check(11.0).kind == K::None);  // exactly the threshold: not yet
  pbh::StallWatch::Report r = w.Check(11.2);
  CHECK(r.kind == K::Stalled && std::fabs(r.seconds - 1.2) < 1e-9 && w.stalled());
  CHECK(w.Check(12).kind == K::None);  // reported once
  r = w.Check(16.3);
  CHECK(r.kind == K::Still && std::fabs(r.seconds - 6.3) < 1e-9);
  CHECK(w.Check(17).kind == K::None);
  CHECK(w.Check(21.3).kind == K::Still);
  w.Beat(22);
  r = w.Check(22.1);
  CHECK(r.kind == K::Recovered && std::fabs(r.seconds - 12) < 1e-9 && !w.stalled());
  CHECK(w.Check(22.5).kind == K::None);
  // A second stall is reported again.
  CHECK(w.Check(23.5).kind == K::Stalled);
  w.Beat(23.6);
  CHECK(w.Check(23.7).kind == K::Recovered);
  // Regular beats: never a report.
  pbh::StallWatch b(1.0, 5.0);
  bool any = false;
  for (int i = 0; i < 100; i++) {
    b.Beat(i * 0.25);
    any = any || b.Check(i * 0.25 + 0.2).kind != K::None;
  }
  CHECK(!any);
}

void TestRemoteInput() {
  using pbh::ParseRemoteInput;
  using pbh::RemoteInputDesc;
  using pbh::SelectionScript;
  using K = RemoteInputDesc::Kind;
  auto m = ParseRemoteInput({{"type", "mouse"}, {"phase", "down"}, {"button", "left"}, {"x", "0.5"}, {"y", "0.25"}, {"clicks", "1"}, {"mods", "0"}},
                            800, 600, 0);
  CHECK(m && m->kind == K::Mouse && m->type == "mousePressed" && m->x == 400 && m->y == 150 && m->clicks == 1);
  // Page zoom 1 level = factor 1.2: CSS px = points / 1.2.
  auto z = ParseRemoteInput({{"type", "mouse"}, {"phase", "move"}, {"button", "none"}, {"x", "0.6"}, {"y", "0.6"}, {"clicks", "0"}, {"mods", "0"}},
                            1200, 600, 1);
  CHECK(z && std::abs(z->x - 600) < 1e-9 && std::abs(z->y - 300) < 1e-9 && z->type == "mouseMoved");
  // Fractions outside 0...1, non-decimal, missing/extra keys, unknown type: refused (the daemon clamps first).
  CHECK(!ParseRemoteInput({{"type", "mouse"}, {"phase", "down"}, {"button", "left"}, {"x", "1.5"}, {"y", "0"}, {"clicks", "1"}, {"mods", "0"}}, 800, 600, 0));
  CHECK(!ParseRemoteInput({{"type", "mouse"}, {"phase", "down"}, {"button", "left"}, {"x", "nan"}, {"y", "0"}, {"clicks", "1"}, {"mods", "0"}}, 800, 600, 0));
  CHECK(!ParseRemoteInput({{"type", "mouse"}, {"phase", "down"}, {"button", "left"}, {"x", "0"}, {"y", "0"}, {"clicks", "1"}}, 800, 600, 0));
  CHECK(!ParseRemoteInput({{"type", "drag"}}, 800, 600, 0));
  auto w = ParseRemoteInput({{"type", "wheel"}, {"x", "0"}, {"y", "1"}, {"dx", "0"}, {"dy", "-0.5"}, {"mods", "0"}}, 800, 600, 0);
  CHECK(w && w->kind == K::Wheel && w->dy == -300 && w->y == 600);
  CHECK(!ParseRemoteInput({{"type", "wheel"}, {"x", "0"}, {"y", "1"}, {"dx", "0"}, {"dy", "11"}, {"mods", "0"}}, 800, 600, 0));
  auto k = ParseRemoteInput({{"type", "key"}, {"phase", "down"}, {"vk", "65"}, {"code", "KeyA"}, {"key", "a"}, {"text", "a"}, {"mods", "0"}, {"commands", ""}}, 800, 600, 0);
  CHECK(k && k->type == "keyDown" && k->text == "a");
  auto raw = ParseRemoteInput({{"type", "key"}, {"phase", "down"}, {"vk", "37"}, {"code", "ArrowLeft"}, {"key", "ArrowLeft"}, {"text", ""}, {"mods", "0"}, {"commands", ""}}, 800, 600, 0);
  CHECK(raw && raw->type == "rawKeyDown");
  auto cmd = ParseRemoteInput({{"type", "key"}, {"phase", "down"}, {"vk", "65"}, {"code", "KeyA"}, {"key", "a"}, {"text", ""}, {"mods", "8"}, {"commands", "selectAll"}}, 800, 600, 0);
  CHECK(cmd && cmd->commands == std::vector<std::string>{"selectAll"} && cmd->modifiers == 4);  // command -> Meta
  CHECK(!ParseRemoteInput({{"type", "key"}, {"phase", "down"}, {"vk", "67"}, {"code", "KeyC"}, {"key", "c"}, {"text", ""}, {"mods", "4"}, {"commands", "copy"}}, 800, 600, 0));
  CHECK(!ParseRemoteInput({{"type", "key"}, {"phase", "down"}, {"vk", "256"}, {"code", ""}, {"key", ""}, {"text", ""}, {"mods", "0"}, {"commands", ""}}, 800, 600, 0));
  CHECK(!ParseRemoteInput({{"type", "key"}, {"phase", "char"}, {"vk", "0"}, {"code", ""}, {"key", ""}, {"text", std::string(17, 'a')}, {"mods", "0"}, {"commands", ""}}, 800, 600, 0));
  auto t = ParseRemoteInput({{"type", "text"}, {"text", "pasted"}}, 800, 600, 0);
  CHECK(t && t->kind == K::Text);
  CHECK(!ParseRemoteInput({{"type", "text"}, {"text", std::string((16 << 10) + 1, 'a')}}, 800, 600, 0));
  auto c = ParseRemoteInput({{"type", "compose"}, {"text", "ab"}, {"start", "1"}, {"end", "2"}}, 800, 600, 0);
  CHECK(c && c->start == 1 && c->end == 2);
  CHECK(!ParseRemoteInput({{"type", "compose"}, {"text", "ab"}, {"start", "2"}, {"end", "1"}}, 800, 600, 0));
  CHECK(!ParseRemoteInput({{"type", "compose"}, {"text", "ab"}, {"start", "0"}, {"end", "3"}}, 800, 600, 0));
  CHECK(ParseRemoteInput({{"type", "copy"}}, 800, 600, 0)->kind == K::Copy);
  CHECK(!ParseRemoteInput({{"type", "copy"}, {"x", "1"}}, 800, 600, 0));
  CHECK(SelectionScript(true).find("password") != std::string::npos);
  CHECK(SelectionScript(false) != SelectionScript(true));

  // Edge rows beyond the plan's.
  using pbh::ArgMap;
  auto mouse = [](const char* phase, const char* button, const char* x, const char* y, const char* clicks, const char* mods) {
    return ArgMap{{"type", "mouse"}, {"phase", phase}, {"button", button}, {"x", x}, {"y", y}, {"clicks", clicks}, {"mods", mods}};
  };
  auto ok = [](const ArgMap& a) { return ParseRemoteInput(a, 800, 600, 0).has_value(); };
  CHECK(ok(mouse("up", "right", "1", "0", "3", "15")));
  CHECK(ParseRemoteInput(mouse("up", "middle", "0", "0", "2", "8"), 800, 600, 0)->type == "mouseReleased");
  CHECK(ParseRemoteInput(mouse("up", "middle", "0", "0", "2", "8"), 800, 600, 0)->button == "middle");
  CHECK(ParseRemoteInput(mouse("up", "middle", "0", "0", "2", "8"), 800, 600, 0)->modifiers == 4);
  CHECK(ok(mouse("move", "left", "0", "0", "0", "0")));       // move: any button, clicks 0
  CHECK(!ok(mouse("move", "none", "0", "0", "1", "0")));      // move with clicks
  CHECK(!ok(mouse("down", "none", "0", "0", "1", "0")));      // down without a button
  CHECK(!ok(mouse("down", "left", "0", "0", "0", "0")));      // down with 0 clicks
  CHECK(!ok(mouse("down", "left", "0", "0", "4", "0")));      // > 3 clicks
  CHECK(!ok(mouse("down", "left", "0", "0", "1.5", "0")));    // non-integral clicks
  CHECK(!ok(mouse("down", "left", "0", "0", "1", "16")));     // mods > 15
  CHECK(!ok(mouse("down", "left", "0", "0", "1", "-1")));     // negative mods
  CHECK(!ok(mouse("down", "left", "0", "0", "1", "0.5")));    // non-integral mods
  CHECK(!ok(mouse("drag", "left", "0", "0", "1", "0")));      // drags refused
  CHECK(!ok(mouse("Down", "left", "0", "0", "1", "0")));      // exact case
  CHECK(!ok(mouse("down", "back", "0", "0", "1", "0")));      // unknown button
  CHECK(!ok(mouse("down", "left", "-0.01", "0", "1", "0")));  // below 0
  CHECK(!ok(mouse("down", "left", "0", "1.0001", "1", "0")));
  CHECK(!ok(mouse("down", "left", "inf", "0", "1", "0")));
  CHECK(!ok(mouse("down", "left", "0x1", "0", "1", "0")));    // hex
  CHECK(!ok(mouse("down", "left", " 0", "0", "1", "0")));     // whitespace
  CHECK(!ok(mouse("down", "left", "", "0", "1", "0")));       // empty number
  CHECK(!ok(mouse("down", "left", "1e999", "0", "1", "0")));  // overflow = inf
  CHECK(ok(mouse("move", "none", "1e-05", "0", "0", "0")));  // Swift's own spelling of small doubles
  ArgMap extra = mouse("down", "left", "0", "0", "1", "0");
  extra["origin"] = "agent";  // no origin key on this op: an extra key is refused
  CHECK(!ok(extra));
  CHECK(!ok({}));
  CHECK(!ok({{"type", ""}}));
  CHECK(!ok({{"type", "event"}}));
  // Zoom mapping: negative levels enlarge CSS px, absurd levels refused (Chromium's zoom op range is +-10).
  auto zn = ParseRemoteInput(mouse("move", "none", "0.5", "0.5", "0", "0"), 1000, 500, -1);
  CHECK(zn && std::abs(zn->x - 500 * 1.2) < 1e-9 && std::abs(zn->y - 250 * 1.2) < 1e-9);
  auto z2 = ParseRemoteInput(mouse("move", "none", "1", "1", "0", "0"), 1440, 720, 2);
  CHECK(z2 && std::abs(z2->x - 1000) < 1e-9 && std::abs(z2->y - 500) < 1e-9);
  CHECK(!ParseRemoteInput(mouse("move", "none", "0", "0", "0", "0"), 800, 600, 11));
  CHECK(!ParseRemoteInput(mouse("move", "none", "0", "0", "0", "0"), 800, 600, std::nan("")));
  CHECK(!ParseRemoteInput(mouse("move", "none", "0", "0", "0", "0"), -1, 600, 0));
  CHECK(!ParseRemoteInput(mouse("move", "none", "0", "0", "0", "0"), 800, INFINITY, 0));
  // Wheel: deltas scale with the pane and zoom; +-10 inclusive; missing/extra keys refused.
  auto wz = ParseRemoteInput({{"type", "wheel"}, {"x", "0.5"}, {"y", "0.5"}, {"dx", "10"}, {"dy", "-10"}, {"mods", "2"}}, 120, 60, 1);
  CHECK(wz && std::abs(wz->dx - 1000) < 1e-9 && std::abs(wz->dy + 500) < 1e-9 && wz->modifiers == 2 && wz->type.empty());
  CHECK(!ok({{"type", "wheel"}, {"x", "0"}, {"y", "0"}, {"dx", "-10.5"}, {"dy", "0"}, {"mods", "0"}}));
  CHECK(!ok({{"type", "wheel"}, {"x", "0"}, {"y", "0"}, {"dx", "0"}, {"mods", "0"}}));
  CHECK(!ok({{"type", "wheel"}, {"x", "0"}, {"y", "0"}, {"dx", "0"}, {"dy", "0"}, {"mods", "0"}, {"clicks", "0"}}));
  // Key: phases, commands allowlist (exact case, <= kMaxRemoteCommands, unique, no empty item), names, text, vk.
  auto key = [](const char* phase, const char* vk, std::string code, std::string name, std::string text, const char* mods,
                const char* commands) {
    return ArgMap{{"type", "key"}, {"phase", phase}, {"vk", vk}, {"code", code}, {"key", name}, {"text", text}, {"mods", mods}, {"commands", commands}};
  };
  CHECK(ParseRemoteInput(key("up", "65", "KeyA", "a", "a", "0", ""), 800, 600, 0)->type == "keyUp");
  CHECK(ParseRemoteInput(key("char", "0", "", "", "a", "0", ""), 800, 600, 0)->type == "char");
  auto all3 = ParseRemoteInput(key("down", "90", "KeyZ", "z", "", "12", "selectAll,undo,redo"), 800, 600, 0);
  CHECK(all3 && all3->commands == (std::vector<std::string>{"selectAll", "undo", "redo"}) && all3->vk == 90 && all3->modifiers == 5);
  for (const char* bad : {"paste", "cut", "SelectAll", "selectall", "undo,undo", "selectAll,", ",undo", "undo,,redo",
                          "selectAll,undo,redo,undo", "insertText", " undo"}) {
    CHECK_CTX(!ok(key("down", "65", "KeyA", "a", "", "4", bad)), bad);
  }
  // Task 9b: editing/navigation commands (measured: ⌘-arrows, ⌘⌫ do nothing bare); clipboard, kill ring, text
  // insertion (insertTab types a tab where bare Tab moves focus), wrong case, selector colon refused.
  auto left = ParseRemoteInput(key("down", "37", "ArrowLeft", "ArrowLeft", "", "9", "moveToLeftEndOfLineAndModifySelection"), 800, 600, 0);
  CHECK(left && left->commands == std::vector<std::string>{"moveToLeftEndOfLineAndModifySelection"} && left->modifiers == 12);
  for (const char* good : {"moveToLeftEndOfLine", "moveToRightEndOfLine", "moveToBeginningOfDocument", "moveToEndOfDocument",
                           "deleteToBeginningOfLine", "deleteBackward", "deleteForward", "deleteWordBackward", "moveWordLeft",
                           "moveRightAndModifySelection", "moveParagraphBackwardAndModifySelection", "pageDown",
                           "scrollToEndOfDocument", "moveLeft,deleteBackward,moveUp,moveDown,moveRight,undo,redo,selectAll"}) {
    CHECK_CTX(ok(key("down", "37", "ArrowLeft", "ArrowLeft", "", "8", good)), good);
  }
  for (const char* bad : {"copy", "pasteAndMatchStyle", "pasteAsPlainText", "yank", "insertTab", "insertBacktab", "insertNewline",
                          "transpose", "moveLeft:", "MoveLeft", "moveleft", "moveLeft,moveLeft", "moveLeft,paste",
                          "moveLeft,deleteBackward,moveUp,moveDown,moveRight,undo,redo,selectAll,deleteForward"}) {
    CHECK_CTX(!ok(key("down", "37", "ArrowLeft", "ArrowLeft", "", "8", bad)), bad);
  }
  // Every remote command is a host editing command (exact) or undo/redo, and fits a name.
  for (std::string_view name : pbh::RemoteCommands()) {
    std::string s(name);
    CHECK_CTX(s == "undo" || s == "redo" || pbh::IsAllowedEditingCommand(s, true), s.c_str());
    CHECK_CTX(pbh::IsAllowedRemoteCommand(s), s.c_str());
  }
  CHECK(!pbh::IsAllowedRemoteCommand("") && !pbh::IsAllowedRemoteCommand("paste") && !pbh::IsAllowedRemoteCommand("insertTab"));
  CHECK(!ok(key("press", "65", "KeyA", "a", "", "0", "")));
  CHECK(!ok(key("down", "-1", "KeyA", "a", "", "0", "")));
  CHECK(!ok(key("down", "65.5", "KeyA", "a", "", "0", "")));
  CHECK(ok(key("down", "255", "", "", "", "0", "")));
  CHECK(ok(key("down", "65", std::string(32, 'K'), std::string(32, 'k'), std::string(16, 'a'), "0", "")));
  CHECK(!ok(key("down", "65", std::string(33, 'K'), "a", "", "0", "")));
  CHECK(!ok(key("down", "65", "KeyA", std::string(33, 'k'), "", "0", "")));
  CHECK(!ok(key("down", "65", "Key\nA", "a", "", "0", "")));     // C0 in code
  CHECK(!ok(key("down", "65", "KeyA", std::string("a\x7f"), "", "0", "")));  // DEL in key
  CHECK(!ok(key("down", "65", "KeyA", std::string("a\0", 2), "", "0", "")));  // NUL in key
  CHECK(!ok(key("down", "65", "KeyA", "a", "\xc3", "0", "")));  // invalid UTF-8 text
  CHECK(ok(key("down", "13", "Enter", "Enter", "\r", "0", "")));  // Enter's text is \r (control allowed in text)
  ArgMap nokey = key("down", "65", "KeyA", "a", "", "0", "");
  nokey.erase("commands");
  CHECK(!ok(nokey));
  // Modifier keys alone (#545; = Swift BrowserRemoteInput.modifierKeys): rawKeyDown/keyUp of their own name, no text, no
  // commands, never char; Left/Right get CDP location 1/2, everything else 0.
  const struct { const char* code; const char* name; int location; } modifierRows[] = {
      {"ShiftLeft", "Shift", 1}, {"ShiftRight", "Shift", 2}, {"ControlLeft", "Control", 1}, {"ControlRight", "Control", 2},
      {"AltLeft", "Alt", 1},     {"AltRight", "Alt", 2},     {"MetaLeft", "Meta", 1},       {"MetaRight", "Meta", 2},
      {"CapsLock", "CapsLock", 0}};
  for (const auto& row : modifierRows) {
    auto down = ParseRemoteInput(key("down", "16", row.code, row.name, "", "1", ""), 800, 600, 0);
    CHECK_CTX(down && down->type == "rawKeyDown" && down->location == row.location && down->modifiers == 8, row.code);
    auto up = ParseRemoteInput(key("up", "16", row.code, row.name, "", "0", ""), 800, 600, 0);
    CHECK_CTX(up && up->type == "keyUp" && up->location == row.location, row.code);
    CHECK_CTX(!ok(key("down", "16", row.code, "a", "", "0", "")), row.code);              // another key name
    CHECK_CTX(!ok(key("down", "16", row.code, row.name, "a", "0", "")), row.code);        // text
    CHECK_CTX(!ok(key("down", "16", row.code, row.name, "", "0", "selectAll")), row.code);  // commands
    CHECK_CTX(!ok(key("char", "16", row.code, row.name, "", "0", "")), row.code);         // char
  }
  CHECK(ParseRemoteInput(key("down", "65", "KeyA", "Shift", "", "0", ""), 800, 600, 0)->location == 0);  // the code decides
  CHECK(ParseRemoteInput(key("down", "37", "ArrowLeft", "ArrowLeft", "", "0", ""), 800, 600, 0)->location == 0);
  CHECK(ParseRemoteInput(key("down", "96", "Numpad0", "0", "0", "0", ""), 800, 600, 0)->location == 0);
  CHECK(!pbh::IsRemoteModifier("shiftLeft") && !pbh::IsRemoteModifier("Shift") && pbh::IsRemoteModifier("MetaRight"));
  // Text: <= 16 KiB inclusive, empty allowed, valid UTF-8 only.
  CHECK(ok({{"type", "text"}, {"text", std::string(16 << 10, 'a')}}));
  CHECK(ok({{"type", "text"}, {"text", ""}}));
  CHECK(!ok({{"type", "text"}, {"text", "\xff"}}));
  CHECK(!ok({{"type", "text"}}));
  CHECK(!ok({{"type", "text"}, {"text", "a"}, {"mods", "0"}}));
  // Compose: offsets in UTF-16 units (an astral char counts 2), <= 4 KiB, integral, non-negative.
  CHECK(ok({{"type", "compose"}, {"text", "\xf0\x9f\x98\x80"}, {"start", "0"}, {"end", "2"}}));
  CHECK(!ok({{"type", "compose"}, {"text", "\xf0\x9f\x98\x80"}, {"start", "0"}, {"end", "3"}}));
  CHECK(ok({{"type", "compose"}, {"text", ""}, {"start", "0"}, {"end", "0"}}));
  CHECK(!ok({{"type", "compose"}, {"text", "ab"}, {"start", "-1"}, {"end", "1"}}));
  CHECK(!ok({{"type", "compose"}, {"text", "ab"}, {"start", "0.5"}, {"end", "1"}}));
  CHECK(ok({{"type", "compose"}, {"text", std::string(4 << 10, 'a')}, {"start", "0"}, {"end", "4096"}}));
  CHECK(!ok({{"type", "compose"}, {"text", std::string((4 << 10) + 1, 'a')}, {"start", "0"}, {"end", "0"}}));
  CHECK(!ok({{"type", "compose"}, {"text", "\xed\xa0\x80"}, {"start", "0"}, {"end", "0"}}));  // surrogate = invalid
  // Copy/cut: payload-less.
  CHECK(ParseRemoteInput({{"type", "cut"}}, 800, 600, 0)->kind == K::Cut);
  CHECK(!ok({{"type", "cut"}, {"text", ""}}));
  CHECK(!ok({{"type", "Copy"}}));
  // Selection script: fixed text, cut only adds the deletions, result capped at 1 MiB UTF-16 units in the page.
  std::string copy = SelectionScript(false), cut = SelectionScript(true);
  CHECK(copy.find("setRangeText") == std::string::npos && copy.find("execCommand") == std::string::npos);
  CHECK(cut.find("setRangeText") != std::string::npos && cut.find("execCommand('delete')") != std::string::npos);
  CHECK(copy.find("slice(0,L)") != std::string::npos && copy.find("password") != std::string::npos);
  CHECK(cut.find("if(t.length>L)return ''") != std::string::npos && copy.find("toWellFormed()") != std::string::npos &&
        cut.find("toWellFormed()") != std::string::npos && copy.find("const L=1048576") != std::string::npos);
  // Cut returns '' on an oversize selection BEFORE any deletion (both branches).
  CHECK(cut.find("if(t.length>L)return '';if(t&&!a.readOnly") != std::string::npos);
  CHECK(cut.find("if(t.length>L)return '';if(t&&a&&a.isContentEditable)") != std::string::npos);
  CHECK(cut.find("setRangeText") > cut.find("if(t.length>L)return ''"));
  // Modifiers: wire order (shift 1, control 2, option 4, command 8) -> CDP (Alt 1, Ctrl 2, Meta 4, Shift 8), every bit and combination.
  CHECK(pbh::CdpModifiers(0) == 0 && pbh::CdpModifiers(1) == 8 && pbh::CdpModifiers(2) == 2 && pbh::CdpModifiers(4) == 1 &&
        pbh::CdpModifiers(8) == 4 && pbh::CdpModifiers(3) == 10 && pbh::CdpModifiers(5) == 9 && pbh::CdpModifiers(9) == 12 &&
        pbh::CdpModifiers(6) == 3 && pbh::CdpModifiers(10) == 6 && pbh::CdpModifiers(12) == 5 && pbh::CdpModifiers(15) == 15);
  for (int wire = 0; wire <= 15; ++wire) {
    std::string ws = std::to_string(wire);
    auto mm = ParseRemoteInput(mouse("down", "left", "0", "0", "1", ws.c_str()), 800, 600, 0);
    auto ww = ParseRemoteInput({{"type", "wheel"}, {"x", "0"}, {"y", "0"}, {"dx", "0"}, {"dy", "0"}, {"mods", ws}}, 800, 600, 0);
    auto kk = ParseRemoteInput({{"type", "key"}, {"phase", "up"}, {"vk", "65"}, {"code", "KeyA"}, {"key", "a"}, {"text", ""}, {"mods", ws}, {"commands", ""}}, 800, 600, 0);
    CHECK(mm && mm->modifiers == pbh::CdpModifiers(wire) && ww && ww->modifiers == pbh::CdpModifiers(wire) && kk &&
          kk->modifiers == pbh::CdpModifiers(wire));
  }
  CHECK(!ok(mouse("down", "left", "0", "0", "1", "16")) && !ok(mouse("down", "left", "0", "0", "1", "-1")));
  // Utf16Length / TruncateUtf8 (host-side 1 MiB byte cap of the reply text).
  CHECK(pbh::Utf16Length("a\xc3\xa9\xe2\x82\xac\xf0\x9f\x98\x80") == std::optional<size_t>(5));
  CHECK(!pbh::Utf16Length("\xc0\x80"));  // overlong
  CHECK(pbh::TruncateUtf8("abc", 3) == "abc");
  CHECK(pbh::TruncateUtf8("abc", 2) == "ab");
  CHECK(pbh::TruncateUtf8("a\xe2\x82\xac", 3) == "a");  // never splits a code point
  CHECK(pbh::TruncateUtf8("a\xe2\x82\xac", 4) == "a\xe2\x82\xac");
  std::string big(pbh::kMaxSelectionBytes - 1, 'a');
  big += "\xc3\xa9";
  CHECK(pbh::TruncateUtf8(big, pbh::kMaxSelectionBytes).size() == pbh::kMaxSelectionBytes - 1);
}

void TestAppearanceScheme() {
  using pbh::AppearanceScheme;
  for (const char* ok : {"light", "dark", ""}) {
    auto r = AppearanceScheme({{"scheme", ok}});
    CHECK_CTX(r && *r == ok, ok);
  }
  CHECK(!AppearanceScheme({}));
  CHECK(!AppearanceScheme({{"scheme", "Dark"}}));
  CHECK(!AppearanceScheme({{"scheme", "LIGHT"}}));
  CHECK(!AppearanceScheme({{"scheme", "auto"}}));
  CHECK(!AppearanceScheme({{"scheme", "no-preference"}}));
  CHECK(!AppearanceScheme({{"scheme", " dark"}}));
  CHECK(!AppearanceScheme({{"scheme", "dark\n"}}));
  CHECK(!AppearanceScheme({{"scheme", std::string("dark\0", 5)}}));
  CHECK(!AppearanceScheme({{"scheme", "dark"}, {"x", "1"}}));
  CHECK(!AppearanceScheme({{"scheme", ""}, {"x", "1"}}));
  CHECK(!AppearanceScheme({{"theme", "dark"}}));
}

void TestTabOps() {
  // remoteinput (#317) is a tab op but never gives agent control (person origin): only cdp does.
  CHECK(!pbh::GivesAgentControl("remoteinput"));
  CHECK(!pbh::GivesAgentControl("appearance"));  // the person's override never hands the tab to the agent rules
  for (const char* op : {"tab.create", "tab.destroy", "nav", "back", "forward", "reload", "geometry", "input", "zoom",
                         "screencast", "cdp", "viewer", "answer", "remoteinput", "site.clear", "appearance", "background"}) {
    CHECK_CTX(pbh::IsTabOp(op), op);
  }
  for (const char* op : {"hello", "stats", "auth", "Viewer", ""}) CHECK_CTX(!pbh::IsTabOp(op), op);
}

// #1667: which pages may be hidden, and what brings one back.
void TestPageBackground() {
  CHECK(!pbh::GivesAgentControl("background"));
  CHECK(!pbh::IsInspectorSurfaceOp("background"));
  for (const char* op : {"background", "sleep.check", "capture", "section", "appearance", "tab.destroy"}) CHECK_CTX(!pbh::BringsPageBack(op), op);
  for (const char* op : {"viewer", "geometry", "input", "remoteinput", "cdp", "nav", "back", "forward", "reload", "zoom", "screencast",
                         "answer", "element", "find", "inspector.open", "inspector.close", "a.new.op"}) {
    CHECK_CTX(pbh::BringsPageBack(op), op);
  }
  using pbh::MayHidePage;
  CHECK(MayHidePage({.idle = pbh::kBackgroundAfterUseSeconds}));
  CHECK(!MayHidePage({.idle = pbh::kBackgroundAfterUseSeconds - 0.1}));
  CHECK(!MayHidePage({.viewed = true, .idle = 1000}));
  CHECK(!MayHidePage({.casting = true, .idle = 1000}));
  CHECK(!MayHidePage({.inspected = true, .idle = 1000}));
  CHECK(!MayHidePage({.prompting = true, .idle = 1000}));
  CHECK(pbh::BackgroundArg({{"on", "true"}}) == true && pbh::BackgroundArg({{"on", "false"}}) == false);
  for (const pbh::ArgMap& bad : {pbh::ArgMap{}, {{"on", "1"}}, {{"on", ""}}, {{"attached", "true"}}, {{"on", "true"}, {"x", "1"}}}) {
    CHECK(!pbh::BackgroundArg(bad));
  }
}

void TestSiteClear() {
  for (const char* ok : {"example.com", "a.b.co.uk", "127.0.0.1", "xn--bcher-kva.example", "a-b.c"}) {
    CHECK_CTX(pbh::IsValidSite(ok), ok);
  }
  std::string longest(253, 'a');
  CHECK(pbh::IsValidSite(longest));
  CHECK(!pbh::IsValidSite(std::string(254, 'a')));
  for (const char* bad : {"", "Example.com", "a..b", ".example.com", "example.com.", "example.com/", "evil.com@x",
                          "a b.com", "a\tb.com", "b\xC3\xBC" "cher.de", "exa_mple.com", "[::1]", "a:80", "a.com\n"}) {
    CHECK_CTX(!pbh::IsValidSite(bad), bad);
  }
  CHECK(pbh::SiteArg({{"site", "example.com"}}) == std::optional<std::string>("example.com"));
  CHECK(!pbh::SiteArg({}));
  CHECK(!pbh::SiteArg({{"site", "Example.com"}}));
  CHECK(!pbh::SiteArg({{"site", "example.com"}, {"origin", "person"}}));
  CHECK(!pbh::SiteArg({{"sites", "example.com"}}));
  std::vector<std::string> origins = pbh::SiteOrigins("example.com");
  CHECK(origins == (std::vector<std::string>{"https://example.com", "http://example.com", "https://www.example.com",
                                             "http://www.example.com"}));
  // A host ending in a number must be an IPv4 address: `www.<it>` is not a URL (Chromium 158 refuses the call).
  for (const char* numeric : {"127.0.0.1", "192.168.1.20", "10.1", "a.5"}) {
    std::string s = numeric;
    CHECK_CTX(pbh::SiteOrigins(s) == (std::vector<std::string>{"https://" + s, "http://" + s}), numeric);
  }
  CHECK(pbh::SiteOrigins("1.example").size() == 4);
  CHECK(pbh::SiteOrigins("a1").size() == 4);
  CHECK(pbh::CookieDomainInSite("example.com", "example.com"));
  CHECK(pbh::CookieDomainInSite(".example.com", "example.com"));
  CHECK(pbh::CookieDomainInSite("www.example.com", "example.com"));
  CHECK(pbh::CookieDomainInSite(".A.B.Example.com", "example.com"));
  CHECK(!pbh::CookieDomainInSite("badexample.com", "example.com"));
  CHECK(!pbh::CookieDomainInSite(".badexample.com", "example.com"));
  CHECK(!pbh::CookieDomainInSite("example.com.evil.com", "example.com"));
  CHECK(!pbh::CookieDomainInSite("com", "example.com"));
  CHECK(!pbh::CookieDomainInSite("", "example.com"));
  CHECK(!pbh::CookieDomainInSite("..example.com", "example.com"));
  pbh::SingleFlight gate;
  CHECK(gate.TryBegin() && gate.busy());
  CHECK(!gate.TryBegin());
  gate.End();
  CHECK(!gate.busy() && gate.TryBegin());
  CHECK(pbh::ClearFailureMessage(true, true).empty());
  CHECK(pbh::ClearFailureMessage(false, true) == "site.clear failed: cookies");
  CHECK(pbh::ClearFailureMessage(true, false) == "site.clear failed: storage");
  CHECK(pbh::ClearFailureMessage(false, false) == "site.clear failed: cookies, storage");
  // The agent's cdp path must never reach site data: Storage.* / Network.* stay refused (site.clear is a host op).
  for (const char* no : {"Storage.clearDataForOrigin", "Storage.getCookies", "Storage.clearCookies",
                         "Network.getAllCookies", "Network.deleteCookies", "Network.clearBrowserCookies",
                         "Network.getCookies", "Network.setCookies", "Network.setCookie"}) {
    pbh::CdpCall call;
    call.method = no;
    std::optional<pbh::CdpError> err = pbh::CdpRefusal(call, Origin::Agent);
    CHECK_CTX(err && err->code == -32601, no);
  }
}

// ClearLifecycle (#321): the end-of-job state machine. Rows = event sequences; the checks are the actions each event
// returns and the totals over the whole sequence (the gate, the registry and the reply each fire exactly once).
void TestClearLifecycle() {
  using pbh::ClearLifecycle;
  using pbh::ClearOutcome;
  enum Ev { Created, Closed, Done, DoneFail, Timeout, Shutdown, Crash, Backstop };
  struct Row {
    const char* name;
    std::vector<Ev> events;
    ClearOutcome outcome;
    int answers, gates, registry, closes;  // totals over the sequence
    bool run;                              // some event started the work
    bool released;
  };
  const Row rows[] = {
      {"normal", {Created, Done, Closed}, ClearOutcome::Success, 1, 1, 1, 1, true, true},
      {"failed devtools", {Created, DoneFail, Closed}, ClearOutcome::Failed, 1, 1, 1, 1, true, true},
      {"timeout before the browser exists", {Timeout}, ClearOutcome::TimedOut, 1, 1, 1, 0, false, true},
      {"timeout before browser, late created closes it, late closed adds nothing", {Timeout, Created, Closed},
       ClearOutcome::TimedOut, 1, 1, 1, 1, false, true},
      {"timeout before browser, created never comes, backstop adds nothing", {Timeout, Backstop},
       ClearOutcome::TimedOut, 1, 1, 1, 0, false, true},
      {"timeout after the browser exists: close asked, reply after closed", {Created, Timeout, Closed},
       ClearOutcome::TimedOut, 1, 1, 1, 1, true, true},
      {"timeout, close never reported: backstop answers and releases", {Created, Timeout, Backstop},
       ClearOutcome::TimedOut, 1, 1, 1, 2, true, true},
      {"backstop then the late close adds nothing", {Created, Timeout, Backstop, Closed}, ClearOutcome::TimedOut, 1, 1,
       1, 2, true, true},
      {"quit before the browser exists", {Shutdown}, ClearOutcome::Shutdown, 1, 1, 1, 0, false, true},
      {"quit during the job", {Created, Shutdown, Closed}, ClearOutcome::Shutdown, 1, 1, 1, 1, true, true},
      {"renderer crash", {Created, Crash, Closed}, ClearOutcome::Crashed, 1, 1, 1, 1, true, true},
      {"browser closed unexpectedly", {Created, Closed}, ClearOutcome::ClosedUnexpectedly, 1, 1, 1, 0, true, true},
      {"closed before created", {Closed}, ClearOutcome::ClosedUnexpectedly, 1, 1, 1, 0, false, true},
      {"duplicate created", {Created, Created, Done, Closed}, ClearOutcome::Success, 1, 1, 1, 1, true, true},
      {"duplicate done and closed", {Created, Done, Done, Closed, Closed}, ClearOutcome::Success, 1, 1, 1, 1, true,
       true},
      {"first outcome wins", {Created, Done, Timeout, Crash, Shutdown, DoneFail, Closed}, ClearOutcome::Success, 1, 1,
       1, 1, true, true},
      {"timeout then done", {Created, Timeout, Done, Closed}, ClearOutcome::TimedOut, 1, 1, 1, 1, true, true},
      {"duplicate timeouts", {Timeout, Timeout, Backstop, Backstop}, ClearOutcome::TimedOut, 1, 1, 1, 0, false, true},
      {"done after release is ignored", {Timeout, Done, DoneFail}, ClearOutcome::TimedOut, 1, 1, 1, 0, false, true},
  };
  for (const Row& r : rows) {
    ClearLifecycle l;
    int answers = 0, gates = 0, registry = 0, closes = 0;
    bool run = false;
    for (Ev e : r.events) {
      ClearLifecycle::Actions a;
      switch (e) {
        case Created: a = l.OnBrowserCreated(); break;
        case Closed: a = l.OnBrowserClosed(); break;
        case Done: a = l.OnDevtoolsDone(true); break;
        case DoneFail: a = l.OnDevtoolsDone(false); break;
        case Timeout: a = l.OnTimeout(); break;
        case Shutdown: a = l.OnShutdown(); break;
        case Crash: a = l.OnCrash(); break;
        case Backstop: a = l.OnBackstop(); break;
      }
      answers += a.answer;
      gates += a.release_gate;
      registry += a.release_registry;
      closes += a.close_browser;
      run = run || a.run;
    }
    CHECK_CTX(l.outcome() == r.outcome, r.name);
    CHECK_CTX(answers == r.answers, r.name);
    CHECK_CTX(gates == r.gates, r.name);
    CHECK_CTX(registry == r.registry, r.name);
    CHECK_CTX(closes == r.closes, r.name);
    CHECK_CTX(run == r.run, r.name);
    CHECK_CTX(l.released() == r.released, r.name);
  }
  {  // timeout with the browser: nothing answered until it is closed
    ClearLifecycle l;
    CHECK(l.OnBrowserCreated().run);
    ClearLifecycle::Actions t = l.OnTimeout();
    CHECK(t.close_browser && !t.answer && !t.release_gate && !t.release_registry && !l.released());
    ClearLifecycle::Actions c = l.OnBrowserClosed();
    CHECK(c.answer && c.release_gate && c.release_registry && c.forget_job && l.released());
  }
  {  // timeout without a browser: released at once, the job must be kept for a late browser (no forget)
    ClearLifecycle l;
    ClearLifecycle::Actions t = l.OnTimeout();
    CHECK(t.answer && t.release_gate && t.release_registry && !t.close_browser && !t.forget_job);
    ClearLifecycle::Actions late = l.OnBrowserCreated();
    CHECK(late.close_browser && !late.run && !late.answer && !late.release_gate && !late.release_registry);
    ClearLifecycle::Actions closed = l.OnBrowserClosed();
    CHECK(closed.forget_job && !closed.answer && !closed.release_gate && !closed.release_registry);
  }
  {  // second site.clear while one runs -> busy; accepted after the release (the gate follows release_gate)
    pbh::SingleFlight gate;
    ClearLifecycle first;
    CHECK(gate.TryBegin());
    CHECK(first.OnBrowserCreated().run);
    CHECK(!gate.TryBegin());  // busy
    CHECK(first.OnDevtoolsDone(true).close_browser);
    CHECK(!gate.TryBegin());  // still busy until its browser is closed
    if (first.OnBrowserClosed().release_gate) gate.End();
    CHECK(gate.TryBegin());   // accepted
    // a stuck first job (never created) is released by the timeout, the next one is accepted
    pbh::SingleFlight g2;
    ClearLifecycle stuck;
    CHECK(g2.TryBegin() && !g2.TryBegin());
    if (stuck.OnTimeout().release_gate) g2.End();
    CHECK(g2.TryBegin());
  }
  CHECK(pbh::kSiteClearBackstopSeconds > 0);
}

// Network.deleteCookies params (#321): the partitionKey of a CHIPS cookie travels back verbatim.
void TestDeleteCookieParams() {
  CHECK(pbh::DeleteCookieParams("a", "example.com", "/", "") == R"({"name":"a","domain":"example.com","path":"/"})");
  CHECK(pbh::DeleteCookieParams("a", ".example.com", "/p",
                                R"({"topLevelSite":"https://top.test","hasCrossSiteAncestor":false})") ==
        R"({"name":"a","domain":".example.com","path":"/p","partitionKey":{"topLevelSite":"https://top.test","hasCrossSiteAncestor":false}})");
  CHECK(pbh::DeleteCookieParams("a", "example.com", "/", R"("https://top.test")") ==
        R"({"name":"a","domain":"example.com","path":"/","partitionKey":"https://top.test"})");
  CHECK(pbh::DeleteCookieParams("q\"x", "d", "/\n", "") == R"({"name":"q\"x","domain":"d","path":"/\n"})");
}

// #398: which favicon candidate the tab fetches, and what goes out in `favicon{url,png}`.
void TestFavicon() {
  using pbh::PickFaviconUrl;
  const std::string longHttp = "https://example.com/" + std::string(pbh::kMaxFaviconUrlBytes, 'a');
  const std::string bigData = "data:image/png;base64," + std::string(pbh::kMaxFaviconDataUrlBytes, 'A');
  struct Row {
    std::vector<std::string> candidates;
    std::optional<std::string> agent, person;
  };
  const std::vector<Row> rows = {
      {{}, std::nullopt, std::nullopt},
      {{"https://example.com/favicon.ico"}, "https://example.com/favicon.ico", "https://example.com/favicon.ico"},
      {{"HTTP://Example.com/a.png"}, "HTTP://Example.com/a.png", "HTTP://Example.com/a.png"},
      // Loopback/LAN: the person's page may load it, the agent's may not (same rule as every subresource).
      {{"http://127.0.0.1:5173/favicon.ico"}, std::nullopt, "http://127.0.0.1:5173/favicon.ico"},
      {{"http://192.168.1.4/i.png", "https://cdn.test/i.png"}, "https://cdn.test/i.png", "http://192.168.1.4/i.png"},
      {{"http://localhost/i.png"}, std::nullopt, "http://localhost/i.png"},
      // Link-local: never.
      {{"http://169.254.169.254/latest/i.png"}, std::nullopt, std::nullopt},
      {{"http://[fe80::1]/i.png"}, std::nullopt, std::nullopt},
      // Inline images: no network; capped.
      {{"data:image/png;base64,iVBORw0KGgo="}, "data:image/png;base64,iVBORw0KGgo=", "data:image/png;base64,iVBORw0KGgo="},
      {{"DATA:image/svg+xml,<svg/>"}, "DATA:image/svg+xml,<svg/>", "DATA:image/svg+xml,<svg/>"},
      {{bigData, "https://a.test/i.png"}, "https://a.test/i.png", "https://a.test/i.png"},
      // Not an image source we fetch.
      {{"data:text/html,<b>", "javascript:alert(1)", "blob:https://a.test/1", "file:///etc/passwd", "ftp://a.test/i.png",
        "chrome://favicon/x", "", "relative.png"},
       std::nullopt,
       std::nullopt},
      {{longHttp}, std::nullopt, std::nullopt},
  };
  for (const Row& r : rows) {
    std::string ctx = r.candidates.empty() ? "(none)" : r.candidates[0].substr(0, 60);
    CHECK_CTX(PickFaviconUrl(r.candidates, Origin::Agent) == r.agent, ctx.c_str());
    CHECK_CTX(PickFaviconUrl(r.candidates, Origin::Person) == r.person, ctx.c_str());
  }

  CHECK(pbh::Base64("") == "");
  CHECK(pbh::Base64("f") == "Zg==");
  CHECK(pbh::Base64("fo") == "Zm8=");
  CHECK(pbh::Base64("foo") == "Zm9v");
  CHECK(pbh::Base64("foob") == "Zm9vYg==");
  CHECK(pbh::Base64(std::string("\xff\xfe\x00", 3)) == "//4A");

  const std::string png = std::string("\x89PNG\r\n\x1a\n", 8) + "body";
  CHECK(pbh::FaviconPayload(png, 32, 32) == pbh::Base64(png));
  CHECK(pbh::FaviconPayload(png, 1, 1) == pbh::Base64(png));
  CHECK(pbh::FaviconPayload(png, pbh::kMaxFaviconPixels, pbh::kMaxFaviconPixels) == pbh::Base64(png));
  CHECK(pbh::FaviconPayload(png, pbh::kMaxFaviconPixels + 1, 16).empty());
  CHECK(pbh::FaviconPayload(png, 16, pbh::kMaxFaviconPixels + 1).empty());
  CHECK(pbh::FaviconPayload(png, 0, 16).empty());
  CHECK(pbh::FaviconPayload("", 16, 16).empty());
  CHECK(pbh::FaviconPayload("GIF89a", 16, 16).empty());
  std::string atCap = png + std::string(pbh::kMaxFaviconPngBytes - png.size(), 'x');
  CHECK(!pbh::FaviconPayload(atCap, 16, 16).empty());
  CHECK(pbh::FaviconPayload(atCap + "x", 16, 16).empty());
  CHECK(pbh::kMaxFaviconPngBytes == 16384);  // = Swift BrowserFavicon.maxBytes
}

// #374 swipe_nav.h: one row per gesture script. Steps: 'b'/'c'/'e'/'x' = scroll phase begin/change/end/cancel, 'm' =
// momentum change, 'w' = phase-less wheel (dx, dy), 'a' = gesture ack (consumed = dx != 0), 'o' = overscroll (acc x =
// dx, acc y = dy, behaviour = beh). Every navigation any step returns is recorded in order.
void TestSwipeNav() {
  using pbh::SwipeNav;
  struct Step {
    char k;
    double dx = 0, dy = 0;
    double t = 0;
    int beh = pbh::kOverscrollBehaviorAuto;
  };
  struct Row {
    const char* name;
    std::vector<Step> steps;
    std::string want;  // B back, F forward, S a momentum step swallowed
  };
  auto swipe = [](double dx, int n, double t0 = 0) {  // begin + n changes of dx, 16 ms apart
    std::vector<Step> s{{'b', dx > 0 ? 8.0 : -8.0, 0, t0}};
    for (int i = 0; i < n; ++i) s.push_back({'c', dx, 0, t0 + 0.016 * (i + 1)});
    return s;
  };
  auto cat = [](std::vector<Step> a, const std::vector<Step>& b) {
    a.insert(a.end(), b.begin(), b.end());
    return a;
  };
  const std::vector<Step> left = {{'a'}, {'o', -16, 0, 0.02}};   // unconsumed, overscroll at the left edge
  const std::vector<Step> right = {{'a'}, {'o', 16, 0, 0.02}};
  const std::vector<Row> rows = {
      {"left edge, 368 pt right -> back", cat(cat(swipe(30, 12), left), {{'e', 0, 0, 0.3}}), "B"},
      {"right edge, 368 pt left -> forward", cat(cat(swipe(-30, 12), right), {{'e', 0, 0, 0.3}}), "F"},
      {"decided at the end, not before", cat(swipe(30, 12), left), ""},
      {"exactly kMinTravel -> back", cat(cat(swipe(28, 5), left), {{'c', 2}, {'e', 0, 0, 0.3}}), "B"},
      {"short of kMinTravel -> none", cat(cat(swipe(28, 5), left), {{'c', 1.9}, {'e', 0, 0, 0.3}}), ""},
      {"travel away from the overscrolled edge -> none", cat(cat(swipe(-30, 12), left), {{'e', 0, 0, 0.3}}), ""},
      {"net travel counts reversals (368 - 220 < kMinTravel) -> none",
       cat(cat(swipe(30, 12), left), {{'c', -220}, {'e', 0, 0, 0.3}}), ""},
      {"a reversal that still nets kMinTravel -> back",
       cat(cat(swipe(30, 12), left), {{'c', -218}, {'e', 0, 0, 0.3}}), "B"},
      {"consumed first (page scrolled, then hit the edge) -> none",
       cat(swipe(30, 12), {{'a', 1}, {'a'}, {'o', -16, 0, 0.1}, {'e', 0, 0, 0.3}}), ""},
      {"consumed after the overscroll -> none", cat(cat(swipe(30, 12), left), {{'a', 1}, {'e', 0, 0, 0.3}}), ""},
      {"no overscroll -> none", cat(swipe(30, 12), {{'a'}, {'e', 0, 0, 0.3}}), ""},
      {"vertical overscroll -> none", cat(swipe(30, 12), {{'o', -10, -40, 0.1}, {'e', 0, 0, 0.3}}), ""},
      {"overscroll-behavior-x none -> none", cat(swipe(30, 12), {{'o', -16, 0, 0.1, 0}, {'e', 0, 0, 0.3}}), ""},
      {"overscroll-behavior-x contain -> none", cat(swipe(30, 12), {{'o', -16, 0, 0.1, 2}, {'e', 0, 0, 0.3}}), ""},
      {"mostly vertical travel -> none",
       cat(cat(swipe(30, 12), left), {{'c', 0, 185}, {'e', 0, 0, 0.3}}), ""},
      {"sideways just over twice the vertical -> back",
       cat(cat(swipe(30, 12), left), {{'c', 0, 183}, {'e', 0, 0, 0.3}}), "B"},
      {"cancel -> none, and a late overscroll after it -> none",
       cat(cat(swipe(30, 12), left), {{'x', 0, 0, 0.3}, {'o', -50, 0, 0.35}}), ""},
      {"late overscroll within the grace -> back",
       cat(swipe(30, 12), {{'a'}, {'e', 0, 0, 0.3}, {'o', -16, 0, 0.3 + 0.3}}), "B"},
      {"consumed ack after the end, then a late overscroll -> none",
       cat(swipe(30, 12), {{'e', 0, 0, 0.3}, {'a', 1}, {'o', -16, 0, 0.35}}), ""},
      {"late overscroll past the grace -> none",
       cat(swipe(30, 12), {{'a'}, {'e', 0, 0, 0.3}, {'o', -16, 0, 0.3 + 0.31}}), ""},
      {"one navigation per gesture (more overscroll after it)",
       cat(cat(swipe(30, 12), left), {{'e', 0, 0, 0.3}, {'o', -60, 0, 0.32}, {'m', 30, 0, 0.33}}), "BS"},
      {"momentum after a swipe is swallowed until the next gesture",
       cat(cat(cat(swipe(30, 12), left), {{'e', 0, 0, 0.3}, {'m', 30}, {'m', 20}}), cat(swipe(30, 2, 1), {{'e'}, {'m', 9}})),
       "BSS"},
      {"momentum of an undecided gesture the page didn't scroll is swallowed",
       cat(cat(swipe(30, 2), left), {{'e', 0, 0, 0.1}, {'m', 9}}), "S"},
      {"momentum of a gesture the page scrolled is not swallowed",
       cat(swipe(30, 2), {{'a', 1}, {'e', 0, 0, 0.1}, {'m', 9}}), ""},
      {"cancel ends the swallowing", cat(cat(swipe(30, 12), left), {{'e', 0, 0, 0.3}, {'x'}, {'m', 9}}), "B"},
      {"a phase-less wheel after a swipe is not swallowed", cat(cat(swipe(30, 12), left), {{'e', 0, 0, 0.3}, {'w', 9}}), "B"},
      {"late overscroll after momentum went to the page -> none",
       cat(swipe(30, 12), {{'a'}, {'e', 0, 0, 0.3}, {'m', 9, 0, 0.32}, {'o', -16, 0, 0.35}}), ""},
      {"momentum alone never navigates", {{'o', -16}, {'m', 300}, {'m', 300}, {'e'}}, ""},
      {"phase-less wheel never navigates", {{'w', 300}, {'o', -16}, {'w', 300}}, ""},
      {"overscroll before any gesture is not carried into the next",
       cat({{'o', -16}}, cat(swipe(30, 12, 1), {{'a'}, {'e', 0, 0, 1.3}})), ""},
      {"a new gesture forgets the last one's consumed",
       cat(cat(swipe(30, 12), {{'a', 1}, {'e', 0, 0, 0.3}}), cat(cat(swipe(30, 12, 1), left), {{'e', 0, 0, 1.3}})),
       "B"},
      {"a new gesture forgets the last one's edge",
       cat(cat(cat(swipe(30, 2), left), {{'e', 0, 0, 0.1}}), cat(swipe(30, 12, 1), {{'a'}, {'e', 0, 0, 1.3}})), ""},
      {"acks after the end don't touch a decided gesture",
       cat(cat(swipe(30, 12), left), {{'e', 0, 0, 0.3}, {'a', 1}}), "B"},
  };
  for (const Row& row : rows) {
    pbh::SwipeNavigator nav;
    std::string got;
    for (const Step& s : row.steps) {
      if (s.k == 'm' && nav.Swallows(pbh::ScrollPhase::None, pbh::ScrollMomentum::Change)) {
        got += 'S';  // tab.mm never replays it, nor tells the navigator
        continue;
      }
      SwipeNav r = SwipeNav::None;
      switch (s.k) {
        case 'b': r = nav.OnScroll(pbh::ScrollPhase::Begin, pbh::ScrollMomentum::None, s.dx, s.dy, s.t).nav; break;
        case 'c': r = nav.OnScroll(pbh::ScrollPhase::Change, pbh::ScrollMomentum::None, s.dx, s.dy, s.t).nav; break;
        case 'e': r = nav.OnScroll(pbh::ScrollPhase::End, pbh::ScrollMomentum::None, s.dx, s.dy, s.t).nav; break;
        case 'x': r = nav.OnScroll(pbh::ScrollPhase::Cancel, pbh::ScrollMomentum::None, s.dx, s.dy, s.t).nav; break;
        case 'm': r = nav.OnScroll(pbh::ScrollPhase::None, pbh::ScrollMomentum::Change, s.dx, s.dy, s.t).nav; break;
        case 'w': r = nav.OnScroll(pbh::ScrollPhase::None, pbh::ScrollMomentum::None, s.dx, s.dy, s.t).nav; break;
        case 'a': nav.OnGestureAck(s.dx != 0); break;
        case 'o': r = nav.OnOverscroll(s.dx, s.dy, s.beh, s.t); break;
      }
      if (r != SwipeNav::None) got += r == SwipeNav::Back ? 'B' : 'F';
    }
    CHECK_CTX(got == row.want, row.name);
  }

  // What reaches Chromium ("dx,dy" per event; h = a held change replayed first; - = nothing) and the progress after each.
  struct RouteRow {
    const char* name;
    std::vector<Step> steps;
    std::string want;
  };
  const std::vector<RouteRow> routes = {
      {"a sideways start is probed with 1 pt, then tracked: the page never moves",
       {{'b', 8, 2}, {'c', 30, 0, 0.016}, {'o', -1, 0, 0.02}, {'c', 37, 0, 0.032}, {'c', 75, 0, 0.048}, {'e', 0, 0, 0.1}},
       "1,0.25 - B0.25 - B0.50 - B1.00 0,0"},
      {"forward", {{'b', -30}, {'o', 1, 0, 0.01}, {'c', -45, 0, 0.016}, {'e', 0, 0, 0.1}}, "-1,0 F0.20 - F0.50 0,0"},
      {"a page that scrolls gets everything held with the next event",
       {{'b', 8}, {'c', 30, 1, 0.016}, {'a', 1}, {'c', 30, 0, 0.032}, {'c', 5, 0, 0.048}, {'e', 0, 0, 0.1}},
       "1,0 - 67,1 5,0 0,0"},
      {"or before the end", {{'b', 8}, {'c', 30, 1, 0.016}, {'e', 0, 0, 0.02}}, "1,0 - h37,1 0,0"},
      {"no answer in time: everything goes on",
       {{'b', 8}, {'c', 30, 0, 0.016}, {'c', 30, 0, 0.051}, {'c', 5, 0, 0.06}}, "1,0 - 67,0 5,0"},
      {"overscroll-behavior-x none: the page keeps it",
       {{'b', 8}, {'o', -1, 0, 0.01, 0}, {'c', 30, 0, 0.016}}, "1,0 37,0"},
      {"up and down is never held", {{'b', 1, 8}, {'c', 2, 30, 0.016}, {'e'}}, "1,8 2,30 0,0"},
      {"a begin that doesn't move waits for the first movement",
       {{'b'}, {'c', 8, 0, 0.016}, {'c', 8, 0, 0.032}}, "0,0 1,0 -"},
      {"turning back past the start hands the gesture back",
       {{'b', 3}, {'o', -1, 0, 0.01}, {'c', 10, 0, 0.016}, {'c', -20, 0, 0.032}, {'c', -20, 0, 0.048}},
       "1,0 B0.02 - B0.09 -8,0 -20,0"},
      {"turning up or down hands it back, with no jump sideways",
       {{'b', 3}, {'o', -1, 0, 0.01}, {'c', 5, 4, 0.016}, {'c', 1, 9, 0.032}, {'c', 0, 9, 0.048}},
       "1,0 B0.02 - B0.05 0,13 0,9"},
      {"far but not sideways enough is not there yet",
       {{'b', 8}, {'o', -1, 0, 0.01}, {'c', 192, 120, 0.016}}, "1,0 B0.05 - B0.99"},
      {"a mouse wheel is left alone", {{'w', 30, 4}}, "30,4"},
  };
  for (const RouteRow& row : routes) {
    pbh::SwipeNavigator nav;
    std::string got;
    char buf[64];
    auto add = [&](const std::string& s) { got += (got.empty() ? "" : " ") + s; };
    for (const Step& s : row.steps) {
      if (s.k == 'a') {
        nav.OnGestureAck(s.dx != 0);
        continue;
      }
      if (s.k == 'o') {
        nav.OnOverscroll(s.dx, s.dy, s.beh, s.t);
      } else {
        const pbh::ScrollPhase phase = s.k == 'b'   ? pbh::ScrollPhase::Begin
                                       : s.k == 'c' ? pbh::ScrollPhase::Change
                                       : s.k == 'e' ? pbh::ScrollPhase::End
                                                    : pbh::ScrollPhase::None;
        const pbh::SwipeReplay r = nav.OnScroll(phase, pbh::ScrollMomentum::None, s.dx, s.dy, s.t);
        if (r.held_dx != 0 || r.held_dy != 0) {
          std::snprintf(buf, sizeof buf, "h%g,%g", r.held_dx, r.held_dy);
          add(buf);
        }
        std::snprintf(buf, sizeof buf, "%g,%g", r.dx, r.dy);
        add(r.send ? buf : "-");
      }
      const pbh::SwipeProgress p = nav.Progress();
      if (p.nav != SwipeNav::None) {
        std::snprintf(buf, sizeof buf, "%c%.2f", p.nav == SwipeNav::Back ? 'B' : 'F', p.progress);
        add(buf);
      }
    }
    CHECK_CTX(got == row.want, (std::string(row.name) + ": " + got).c_str());
  }

  // Encodings measured on CEF 156 (method_getTypeEncoding); anything else leaves the hooks off.
  const char* over =
      "v24@0:8r^{DidOverscrollParams={Vector2dF=ff}{Vector2dF=ff}{Vector2dF=ff}{PointF=ff}{OverscrollBehavior=ii}i}16";
  CHECK(pbh::KnownOverscrollEncoding(over));
  CHECK(!pbh::KnownOverscrollEncoding(""));
  CHECK(!pbh::KnownOverscrollEncoding(
      "v24@0:8r^{DidOverscrollParams={Vector2dF=dd}{Vector2dF=ff}{Vector2dF=ff}{PointF=ff}{OverscrollBehavior=ii}i}16"));
  CHECK(!pbh::KnownOverscrollEncoding(
      "v24@0:8r^{DidOverscrollParams={Vector2dF=ff}{Vector2dF=ff}{Vector2dF=ff}{PointF=ff}{OverscrollBehavior=i}i}16"));
  CHECK(!pbh::KnownOverscrollEncoding("v24@0:8r^{Other={Vector2dF=ff}}16"));
  CHECK(!pbh::KnownOverscrollEncoding("v24@0:8@16"));
  CHECK(pbh::KnownGestureAckEncoding("v28@0:8r^v16B24"));
  CHECK(!pbh::KnownGestureAckEncoding("v28@0:8r^v16c24"));
  CHECK(!pbh::KnownGestureAckEncoding("v24@0:8r^v16"));
}

}  // namespace

int main() {
  TestFavicon();
  TestParseArgs();
  TestReadToken();
  TestSocketDirIsOurs();
  TestLockInstance();
  TestTeamRequirement();
  TestPrepareProfile();
  TestNumAndOriginArgs();
  TestEvenPointsAndClip();
  TestSubresourceVerdict();
  TestOriginState();
  TestCdpPolicy();
  TestCdpDragAndScriptLimits();
  TestAuditAndFnv();
  TestCheckNavigation();
  TestRateLimiter();
  TestCdpGate();
  TestPrivatePages();
  TestCdpSite();
  TestOpRanges();
  TestSiteClear();
  TestClearLifecycle();
  TestDeleteCookieParams();
  TestInputPolicy();
  TestEventLimiter();
  TestOutputBudget();
  TestLaunchSwitches();
  TestActivityCounter();
  TestNativeUiBroker();
  TestNativeUiBrokerHolds();
  TestSelectHold();
  TestForeignWindows();
  TestNativeMenus();
  TestNativeFiles();
  TestNativePermissions();
  TestNativeGeometry();
  TestLinkMenu();
  TestLinkOpen();
  TestNativeEvents();
  TestNativeAnswers();
  TestNativeAnswerLines();
  TestRemoteInput();
  TestAppearanceScheme();
  TestTabOps();
  TestPageBackground();
  TestStallWatch();
  TestShutdownChildren();
  TestSwipeNav();
  return pbh_test::TestExit("units");
}
