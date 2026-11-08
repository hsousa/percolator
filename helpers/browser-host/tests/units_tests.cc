// Tests for the host's small pure units: args.h (incl. ReadToken, LockInstance, tab op ranges: create w/h, geometry,
// zoom, screencast), tab_manager.h TabLimitReached (17th tab), peer_verify.h (Team ID), page_rules.h, cdp_policy.h (incl.
// CdpGate: refusal before rate limit, -32000), event_limiter.h, output_budget.h, nav_policy.h, rate_limiter.h,
// input_policy.h, activity_counter.h.
#include <errno.h>
#include <fcntl.h>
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
#include "../src/input_policy.h"
#include "../src/launch_switches.h"
#include "../src/nav_policy.h"
#include "../src/output_budget.h"
#include "../src/page_rules.h"
#include "../src/rate_limiter.h"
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
      rows.push_back({"file:///etc/hosts", o, e, Verdict::BlockScheme});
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
  CHECK(c && c->quality == 85 && c->bitrate == 4e6 && c->maxw * c->maxh <= 4096.0 * 2304.0 &&
        static_cast<int>(c->maxw) % 2 == 0 && c->maxw == c->maxh);
  c = cast({{"maxw", "1280"}, {"maxh", "800"}, {"quality", "1"}, {"bitrate", "100000"}});
  CHECK(c && c->maxw == 1280 && c->maxh == 800 && c->quality == 1 && c->bitrate == 1e5);
  c = cast({{"maxw", "4096"}, {"maxh", "2304"}, {"quality", "100"}, {"bitrate", "100000000"}});
  CHECK(c && c->maxw == 4096 && c->maxh == 2304 && c->quality == 100 && c->bitrate == 1e8);
  for (auto bad : std::vector<pbh::ArgMap>{{{"maxw", "0"}}, {{"maxh", "4097"}}, {{"quality", "0"}},
                                            {{"quality", "101"}}, {{"bitrate", "99999"}}, {{"bitrate", "1e9"}},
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
  for (unsigned c : {0x34u, 0x36u, 0x37u, 0x3Fu, 0x40u, 0x5Du, 0x69u, 0x6Au, 0x6Eu, 0x72u, 0x7Fu, 0xFFu, 0xFFFFu}) {
    CHECK_CTX(!key({{"code", std::to_string(c)}}).has_value(), std::to_string(c).c_str());
    CHECK(!pbh::ShouldEmitKeyUnhandled(static_cast<uint16_t>(c)));
  }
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
  CHECK(key({{"code", "0"}, {"mods", "15"}}) && key({{"code", "0"}, {"mods", "0"}}));
  CHECK(!key({{"code", "0"}, {"mods", "16"}}) && !key({{"code", "0"}, {"mods", "-1"}}) && !key({{"code", "0"}, {"mods", "a"}}));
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
  CHECK(!mouse({{"x", "1"}, {"y", "1"}, {"clicks", "3"}, {"mods", "16"}}));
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
                                             "AimEligibilityComponentExtension"};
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

}  // namespace

int main() {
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
  TestOpRanges();
  TestInputPolicy();
  TestEventLimiter();
  TestOutputBudget();
  TestLaunchSwitches();
  TestActivityCounter();
  return pbh_test::TestExit("units");
}
