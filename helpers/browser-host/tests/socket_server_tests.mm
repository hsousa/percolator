// Tests for pbh::SocketServer (socket_server.h) with real Unix sockets: run dir and socket modes, one owner for
// life, refused extra connections, line splitting, malformed and oversized lines (non-cdp > 2 MiB / arg > 64 KiB =
// invalidRequest, connection kept; cdp `m` exempt), the output budget (events shed,
// replies kept, owner dropped only past the hard cap), inode-checked unlink, accept() backoff on EMFILE.
// Authentication (#341, fake PeerVerifier, fixed token): ok reply then owner, wrong token / other first line /
// pre-auth line over 512 B / timeout closed silently and counted, split auth, auth + pipelined request in order,
// 4 pending max (5th closed), squatters do not lock out a valid auth, first valid auth closes other pending, second
// auth = invalidRequest, owner for life (re-auth after leaving refused), 3 failures -> on_auth_exhausted, verifier
// reject (the peerRefused line, then closed; #1260), wrong uid (seam), probe connect+close not counted, Close()
// with pending connections.
// Media connection (#317): handshake (auth ok, then `media` -> ready), `media` on the owner = invalidRequest, a
// candidate before any owner / wrong token / no `media` / timeout closed and counted, one candidate while owned (others
// closed at once), replacement, control lines (parsed delivered, malformed dropped silently, oversize drops media),
// SendMedia verbatim + per-sid 2 MiB lost-until-keyframe + 64 MiB connection drop, ForgetMediaSid, owner loss closes media.
// Every owner is made with AuthenticatedClient (accept alone no longer makes an owner).
// Callbacks arrive on the main queue: the tests spin the main run loop (Pump/WaitFor).
#import <Foundation/Foundation.h>

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cstring>
#include <functional>
#include <memory>
#include <string>
#include <vector>

#include "../src/media_channel.h"
#include "../src/peer_verify.h"
#include "../src/protocol.h"
#include "../src/socket_server.h"
#include "test_main.h"

namespace {

struct Recorder {
  int connected = 0;
  int lost = 0;
  std::string lost_why;
  std::vector<pbh::Request> requests;
  int media_ready = 0;
  int media_lost = 0;
  std::string media_lost_why;
  std::vector<pbh::Request> controls;
};

pbh::SocketServer::Callbacks Record(Recorder* r) {
  return {
      .on_owner_connected = [r] { r->connected++; },
      .on_request = [r](const pbh::Request& q) { r->requests.push_back(q); },
      .on_owner_lost =
          [r](const char* why) {
            r->lost++;
            r->lost_why = why;
          },
      .on_media_ready = [r] { r->media_ready++; },
      .on_media_control = [r](const pbh::Request& q) { r->controls.push_back(q); },
      .on_media_lost =
          [r](const char* why) {
            r->media_lost++;
            r->media_lost_why = why;
          },
  };
}

void Pump(double seconds) {
  CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + seconds;
  while (CFAbsoluteTimeGetCurrent() < end) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, false);
}

bool WaitFor(const std::function<bool()>& done, double seconds = 3) {
  CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + seconds;
  while (!done()) {
    if (CFAbsoluteTimeGetCurrent() > end) return false;
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, false);
  }
  return true;
}

std::string TempDir(mode_t mode) {
  char tmpl[] = "/tmp/pbh-sock.XXXXXX";
  char* d = mkdtemp(tmpl);
  if (!d) return "";
  chmod(d, mode);
  return d;
}

int Connect(const std::string& path) {
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  sockaddr_un addr{};
  addr.sun_family = AF_UNIX;
  memcpy(addr.sun_path, path.c_str(), path.size() + 1);
  if (connect(fd, reinterpret_cast<sockaddr*>(&addr), sizeof addr) != 0) {
    close(fd);
    return -1;
  }
  int on = 1;
  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
  return fd;
}

void Write(int fd, const std::string& s) {
  size_t off = 0;
  while (off < s.size()) {
    ssize_t w = write(fd, s.data() + off, s.size() - off);
    if (w <= 0) return;
    off += static_cast<size_t>(w);
  }
}

// Reads until `seconds` pass with no data, or EOF (*eof = true). Pumps the main run loop meanwhile.
std::string ReadFor(int fd, double seconds, bool* eof = nullptr) {
  std::string out;
  if (eof) *eof = false;
  CFAbsoluteTime quiet = CFAbsoluteTimeGetCurrent() + seconds;
  while (CFAbsoluteTimeGetCurrent() < quiet) {
    pollfd p{fd, POLLIN, 0};
    if (poll(&p, 1, 5) > 0) {
      char buf[1 << 16];
      ssize_t n = read(fd, buf, sizeof buf);
      if (n <= 0) {
        if (eof) *eof = true;
        return out;
      }
      out.append(buf, static_cast<size_t>(n));
      quiet = CFAbsoluteTimeGetCurrent() + seconds;
    }
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.001, false);
  }
  return out;
}

std::vector<std::string> Lines(const std::string& s) {
  std::vector<std::string> v;
  size_t start = 0;
  for (size_t i = 0; i < s.size(); i++) {
    if (s[i] == '\n') {
      v.push_back(s.substr(start, i - start));
      start = i + 1;
    }
  }
  return v;
}

bool Contains(const std::string& s, const std::string& part) { return s.find(part) != std::string::npos; }

const std::string kToken = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff";
const std::string kOther = "ffeeddccbbaa99887766554433221100ffeeddccbbaa99887766554433221100";

std::string AuthLine(const std::string& token, int64_t id = 0, const std::string& extra = "") {
  return "{\"id\":" + std::to_string(id) + ",\"op\":\"auth\"," + extra + "\"args\":{\"token\":\"" + token + "\"}}\n";
}

// Reads up to and including the first newline (or EOF / `seconds`). Pumps the main run loop meanwhile.
std::string ReadLine(int fd, double seconds, bool* eof = nullptr) {
  std::string out;
  if (eof) *eof = false;
  CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + seconds;
  while (CFAbsoluteTimeGetCurrent() < end && !Contains(out, "\n")) {
    pollfd p{fd, POLLIN, 0};
    if (poll(&p, 1, 5) > 0) {
      char c;
      ssize_t n = read(fd, &c, 1);
      if (n <= 0) {
        if (eof) *eof = true;
        return out;
      }
      out += c;
    }
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.001, false);
  }
  return out;
}

// Sends the auth line on fd and consumes the reply. true when it is `ok`.
bool Authenticate(int fd, const std::string& token = kToken) {
  Write(fd, AuthLine(token));
  std::string got = ReadLine(fd, 3);
  return got == "{\"id\":0,\"ok\":true}\n";
}

// A connected, authenticated owner (the reply consumed), else -1.
int AuthenticatedClient(const std::string& path, const std::string& token = kToken) {
  int fd = Connect(path);
  if (fd < 0) return -1;
  if (!Authenticate(fd, token)) {
    close(fd);
    return -1;
  }
  return fd;
}

// true when the server closed fd without sending anything.
bool ClosedSilently(int fd, double seconds = 2) {
  bool eof = false;
  std::string got = ReadFor(fd, seconds, &eof);
  return eof && got.empty();
}

// A verifier refusal (#1260): exactly the refusal line, then EOF. Byte-identical to the Swift twin's
// `UnixSocketHostLauncherTests` refusal line.
bool RefusedAsPeer(int fd, double seconds = 2) {
  bool eof = false;
  std::string got = ReadFor(fd, seconds, &eof);
  return eof && got == "{\"id\":0,\"ok\":false,\"code\":\"peerRefused\",\"message\":\"peer code signature rejected\"}\n";
}

struct FakeVerifier final : pbh::PeerVerifier {
  std::atomic<bool> accept{true};
  std::atomic<int> calls{0};
  bool Accept(int fd) override {
    calls++;
    return fd >= 0 && accept;
  }
};

void TestBindRules() {
  std::string open = TempDir(0755);
  std::string error;
  {
    pbh::SocketServer s(kToken, nullptr);
    CHECK(!s.Bind(open + "/s.sock", &error));
    CHECK_CTX(Contains(error, "0700"), error.c_str());
    CHECK(access((open + "/s.sock").c_str(), F_OK) != 0);
  }
  {
    pbh::SocketServer s(kToken, nullptr);
    CHECK(!s.Bind("relative.sock", &error));
  }
  std::string dir = TempDir(0700);
  std::string link = open + "/link";
  CHECK(symlink(dir.c_str(), link.c_str()) == 0);
  {
    pbh::SocketServer s(kToken, nullptr);
    CHECK(!s.Bind(link + "/s.sock", &error));  // the run dir itself is a link
  }
  // An existing path is never replaced.
  std::string taken = dir + "/taken.sock";
  FILE* f = fopen(taken.c_str(), "w");
  if (f) fclose(f);
  {
    pbh::SocketServer s(kToken, nullptr);
    CHECK(!s.Bind(taken, &error));
    CHECK(access(taken.c_str(), F_OK) == 0);
  }
  // Created 0600, removed by Close.
  std::string path = dir + "/s.sock";
  {
    pbh::SocketServer s(kToken, nullptr);
    CHECK(s.Bind(path, &error));
    struct stat st{};
    CHECK(lstat(path.c_str(), &st) == 0 && S_ISSOCK(st.st_mode) && (st.st_mode & 0777) == 0600);
    s.Close();
    CHECK(access(path.c_str(), F_OK) != 0);
    s.Close();  // idempotent
  }
  // Close unlinks only our inode: a file put in its place survives.
  {
    pbh::SocketServer s(kToken, nullptr);
    CHECK(s.Bind(path, &error));
    CHECK(unlink(path.c_str()) == 0);
    FILE* g = fopen(path.c_str(), "w");
    if (g) fclose(g);
    s.Close();
    struct stat st{};
    CHECK(lstat(path.c_str(), &st) == 0 && S_ISREG(st.st_mode));
  }
  unlink(path.c_str());
  unlink(taken.c_str());
  unlink(link.c_str());
  rmdir(dir.c_str());
  rmdir(open.c_str());
}

void TestOwnerLifecycle() {
  std::string dir = TempDir(0700);
  std::string path = dir + "/s.sock";
  std::string error;
  Recorder r;
  pbh::SocketServer s(kToken, nullptr);
  CHECK(s.Bind(path, &error));
  s.Start(Record(&r));
  int a = AuthenticatedClient(path);
  CHECK(a >= 0);
  CHECK(WaitFor([&] { return r.connected == 1; }));

  // Second connection while owned: pends as the media candidate; a wrong token closes it at once (counted). A third
  // while a candidate pends: closed at once (not counted). Timeout of a candidate: TestMediaHandshakeRefusals.
  int b = Connect(path);
  CHECK(b >= 0);
  if (b >= 0) Write(b, AuthLine(kOther));
  CHECK(b < 0 || ClosedSilently(b));
  if (b >= 0) close(b);
  CHECK(WaitFor([&] { return s.GetStats().auth_failures == 1 && s.GetStats().pending == 0; }));
  int cand = Connect(path);
  CHECK(WaitFor([&] { return s.GetStats().pending == 1; }));
  int b3 = Connect(path);
  CHECK(b3 < 0 || ClosedSilently(b3, 1));
  if (b3 >= 0) close(b3);
  CHECK(s.GetStats().pending == 1 && s.GetStats().auth_failures == 1);
  close(cand);  // no byte sent: a probe, not counted
  CHECK(WaitFor([&] { return s.GetStats().pending == 0; }));
  CHECK(r.connected == 1 && s.GetStats().auth_failures == 1);

  // Lines split across writes, several per write, CRLF.
  Write(a, "{\"id\":1,\"op\":\"he");
  Pump(0.05);
  CHECK(r.requests.empty());
  Write(a, "llo\"}\n{\"id\":2,\"op\":\"nav\",\"tab\":\"t\",\"args\":{\"url\":\"x\"}}\r\n{\"id\":3,");
  CHECK(WaitFor([&] { return r.requests.size() == 2; }));
  Write(a, "\"op\":\"back\"}\n");
  CHECK(WaitFor([&] { return r.requests.size() == 3; }));
  CHECK(r.requests.size() == 3 && r.requests[0].op == "hello" && r.requests[1].args["url"] == "x" &&
        r.requests[1].tab == "t" && r.requests[2].id == 3);

  // Malformed with an id: answered invalidRequest; without: dropped, nothing delivered.
  Write(a, "{\"id\":7,\"op\":\"nav\",\"args\":{\"n\":1}}\nnot json\n{\"op\":\"x\"}\n");
  std::string got = ReadFor(a, 0.3);
  std::vector<std::string> lines = Lines(got);
  CHECK_CTX(lines.size() == 1 && Contains(got, "\"id\":7") && Contains(got, "\"ok\":false") &&
                Contains(got, "\"code\":\"invalidRequest\""),
            got.c_str());
  CHECK(r.requests.size() == 3);

  // Replies and events reach the owner, in order.
  s.SendReply(pbh::FormatReply(1, true, "", "", {{"version", "v"}}));
  s.SendEvent(pbh::FormatEvent("ready", "", {}));
  got = ReadFor(a, 0.2);
  lines = Lines(got);
  CHECK_CTX(lines.size() == 2 && Contains(lines[0], "\"id\":1") && Contains(lines[1], "\"event\":\"ready\""),
            got.c_str());

  // Owner leaves: reported once; later connections are refused too, even with the right token (owner for life).
  close(a);
  CHECK(WaitFor([&] { return r.lost == 1; }));
  int c = Connect(path);
  if (c >= 0) Write(c, AuthLine(kToken));
  CHECK(c < 0 || ClosedSilently(c));
  if (c >= 0) close(c);
  Pump(0.05);
  CHECK(r.connected == 1 && r.lost == 1);
  s.SendEvent(pbh::FormatEvent("ready", "", {}));  // no owner: dropped quietly
  CHECK(!s.GetStats().owner);
  s.Close();
  CHECK(access(path.c_str(), F_OK) != 0);
  rmdir(dir.c_str());
}

void TestOversizedLines() {
  std::string dir = TempDir(0700);
  std::string path = dir + "/s.sock";
  std::string error;
  pbh::SocketLimits limits;
  limits.max_line = 1024;
  for (bool newline : {false, true}) {
    Recorder r;
    pbh::SocketServer s(kToken, nullptr, pbh::SocketServer::kPreAuthTimeout, limits);
    CHECK(s.Bind(path, &error));
    s.Start(Record(&r));
    int a = AuthenticatedClient(path);
    CHECK(WaitFor([&] { return r.connected == 1; }));
    Write(a, "{\"id\":1,\"op\":\"hello\"}\n");  // a normal line first
    CHECK(WaitFor([&] { return r.requests.size() == 1; }));
    std::string big = "{\"id\":2,\"op\":\"" + std::string(1500, 'x') + "\"}";
    if (newline) big += "\n";
    Write(a, big);
    CHECK_CTX(WaitFor([&] { return r.lost == 1; }), newline ? "with newline" : "unterminated");
    CHECK(Contains(r.lost_why, "over the limit"));
    CHECK(r.requests.size() == 1);
    bool eof = false;
    ReadFor(a, 1, &eof);
    CHECK(eof);
    close(a);
    s.Close();
  }
  rmdir(dir.c_str());
}

// Spec §5: a non-cdp line over kMaxNonCdpLine (or an arg over its bound) is answered invalidRequest and dropped; the
// connection stays and later requests (incl. a cdp line past 2 MiB) go through. Default limits (kMaxLine 32 MiB).
void TestNonCdpLineCap() {
  std::string dir = TempDir(0700);
  std::string path = dir + "/s.sock";
  std::string error;
  Recorder r;
  pbh::SocketServer s(kToken, nullptr);
  CHECK(s.Bind(path, &error));
  s.Start(Record(&r));
  int a = AuthenticatedClient(path);
  CHECK(WaitFor([&] { return r.connected == 1; }));
  std::string pad(pbh::kMaxNonCdpLine, 'x');
  Write(a, "{\"id\":7,\"op\":\"nav\",\"tab\":\"t\",\"args\":{\"url\":\"" + pad + "\"}}\n");
  CHECK(ReadLine(a, 5) == "{\"id\":7,\"ok\":false,\"code\":\"invalidRequest\",\"message\":\"malformed request\"}\n");
  Write(a, "{\"id\":8,\"op\":\"nav\",\"tab\":\"t\",\"args\":{\"url\":\"" + std::string((64 << 10) + 1, 'u') + "\"}}\n");
  CHECK(ReadLine(a, 5) == "{\"id\":8,\"ok\":false,\"code\":\"invalidRequest\",\"message\":\"malformed request\"}\n");
  Write(a, "{\"id\":9,\"op\":\"cdp\",\"tab\":\"t\",\"args\":{\"m\":\"" + pad + "\"}}\n");
  Write(a, "{\"id\":10,\"op\":\"hello\"}\n");
  CHECK(WaitFor([&] { return r.requests.size() == 2; }, 5));
  CHECK(r.requests.size() == 2 && r.requests[0].id == 9 && r.requests[0].args["m"].size() == pad.size());
  CHECK(r.requests.size() == 2 && r.requests[1].id == 10);
  CHECK(r.lost == 0);
  close(a);
  CHECK(WaitFor([&] { return r.lost == 1; }));  // drain the callback before r leaves scope
  s.Close();
  rmdir(dir.c_str());
}

void TestOutputBudget() {
  std::string dir = TempDir(0700);
  std::string path = dir + "/s.sock";
  std::string error;
  pbh::SocketLimits limits;
  limits.output = {64 << 10, 1 << 20, 8 << 10};
  {
    // An owner that stops reading: events are shed, replies kept, one events.dropped once it reads again.
    Recorder r;
    pbh::SocketServer s(kToken, nullptr, pbh::SocketServer::kPreAuthTimeout, limits);
    CHECK(s.Bind(path, &error));
    s.Start(Record(&r));
    int a = AuthenticatedClient(path);
    CHECK(WaitFor([&] { return r.connected == 1; }));
    const int kEvents = 2000;
    std::string pad(1000, 'p');
    for (int i = 0; i < kEvents; i++) s.SendEvent(pbh::FormatEvent("cdp", "t1", {{"n", std::to_string(i)}, {"p", pad}}));
    s.SendReply(pbh::FormatReply(42, true, "", "", {}));
    pbh::SocketServer::Stats st = s.GetStats();  // a barrier: every Send above has run
    CHECK(st.owner);
    CHECK_CTX(st.events_shed > 0, std::to_string(st.queued).c_str());
    std::string got = ReadFor(a, 0.5);
    std::vector<std::string> lines = Lines(got);
    int events = 0, replies = 0;
    uint64_t dropped = 0;
    for (const std::string& l : lines) {
      if (Contains(l, "\"event\":\"cdp\"")) events++;
      if (Contains(l, "\"id\":42")) replies++;
      if (Contains(l, "\"event\":\"events.dropped\"")) {
        CHECK(Contains(l, "\"reason\":\"backlog\""));
        size_t at = l.find("\"count\":\"");
        if (at != std::string::npos) dropped += std::strtoull(l.c_str() + at + 9, nullptr, 10);
      }
    }
    CHECK(replies == 1);
    CHECK_CTX(dropped > 0 && events + static_cast<int>(dropped) == kEvents,
              (std::to_string(events) + " + " + std::to_string(dropped)).c_str());
    CHECK(dropped == s.GetStats().events_shed);
    CHECK(r.lost == 0);
    // Delivery resumes normally.
    s.SendEvent(pbh::FormatEvent("ready", "", {}));
    got = ReadFor(a, 0.2);
    CHECK(Contains(got, "\"event\":\"ready\""));
    s.Close();  // before the client goes: no owner-lost callback may outlive `r`
    close(a);
    Pump(0.1);
  }
  {
    // Replies past the hard cap: the owner is dropped (the host would quit).
    Recorder r;
    pbh::SocketServer s(kToken, nullptr, pbh::SocketServer::kPreAuthTimeout, limits);
    CHECK(s.Bind(path, &error));
    s.Start(Record(&r));
    int a = AuthenticatedClient(path);
    CHECK(WaitFor([&] { return r.connected == 1; }));
    std::string pad(1000, 'r');
    for (int i = 0; i < 3000; i++) s.SendReply(pbh::FormatReply(i, true, "", "", {{"p", pad}}));
    CHECK(WaitFor([&] { return r.lost == 1; }));
    CHECK(Contains(r.lost_why, "replies over the limit"));
    close(a);
    s.Close();
  }
  rmdir(dir.c_str());
}

void TestAcceptBackoff() {
  std::string dir = TempDir(0700);
  std::string path = dir + "/s.sock";
  std::string error;
  Recorder r;
  pbh::SocketServer s(kToken, nullptr);
  CHECK(s.Bind(path, &error));
  s.Start(Record(&r));
  rlimit old{};
  getrlimit(RLIMIT_NOFILE, &old);
  rlimit low = old;
  low.rlim_cur = 256;
  setrlimit(RLIMIT_NOFILE, &low);
  int client = socket(AF_UNIX, SOCK_STREAM, 0);
  std::vector<int> filler;
  for (;;) {
    int fd = dup(STDERR_FILENO);
    if (fd < 0) break;
    filler.push_back(fd);
  }
  sockaddr_un addr{};
  addr.sun_family = AF_UNIX;
  memcpy(addr.sun_path, path.c_str(), path.size() + 1);
  int rc = connect(client, reinterpret_cast<sockaddr*>(&addr), sizeof addr);  // waits in the backlog
  CHECK(rc == 0);
  Pump(0.5);
  uint64_t errors = s.GetStats().accept_errors;
  // 100 ms backoff: a handful of attempts in 0.5 s, not a spin.
  CHECK_CTX(errors >= 1 && errors <= 10, std::to_string(errors).c_str());
  CHECK(r.connected == 0);
  for (int fd : filler) close(fd);
  setrlimit(RLIMIT_NOFILE, &old);
  // XNU drops the connection whose accept failed (EMFILE after dequeue): that client sees EOF, never an owner.
  bool eof = false;
  ReadFor(client, 0.3, &eof);
  if (eof) {
    close(client);
    client = AuthenticatedClient(path);  // descriptors back: the next connection authenticates and becomes the owner
  } else {
    CHECK(Authenticate(client));
  }
  CHECK(WaitFor([&] { return r.connected == 1; }));
  CHECK(s.GetStats().accept_errors == errors);  // no failures once descriptors are back
  close(client);
  CHECK(WaitFor([&] { return r.lost == 1; }));
  s.Close();
  rmdir(dir.c_str());
}


// A started server in a fresh 0700 dir; tears down in order (server before the recorder goes).
struct Rig {
  std::string dir, path;
  Recorder r;
  FakeVerifier verifier;
  std::unique_ptr<pbh::SocketServer> s;
  explicit Rig(double timeout = pbh::SocketServer::kPreAuthTimeout, bool with_verifier = true,
               std::function<void(pbh::SocketServer&)> setup = nullptr, pbh::SocketServer::Callbacks* cbs = nullptr) {
    dir = TempDir(0700);
    path = dir + "/s.sock";
    s = std::make_unique<pbh::SocketServer>(kToken, with_verifier ? &verifier : nullptr, timeout);
    std::string error;
    CHECK_CTX(s->Bind(path, &error), error.c_str());
    if (setup) setup(*s);
    s->Start(cbs ? *cbs : Record(&r));
  }
  ~Rig() {
    s->Close();
    Pump(0.05);
    s.reset();
    rmdir(dir.c_str());
  }
  pbh::SocketServer::Stats Stats() { return s->GetStats(); }
  bool WaitPending(size_t n) {
    return WaitFor([&] { return Stats().pending == n; });
  }
};

void TestAuthOk() {
  Rig rig;
  int a = Connect(rig.path);
  CHECK(a >= 0);
  CHECK(rig.WaitPending(1));
  CHECK(rig.r.connected == 0 && !rig.Stats().owner);  // accepted is not owner
  Write(a, AuthLine(kToken, 5));
  std::string got = ReadLine(a, 3);
  CHECK_CTX(got == "{\"id\":5,\"ok\":true}\n", got.c_str());
  CHECK(WaitFor([&] { return rig.r.connected == 1; }));
  pbh::SocketServer::Stats st = rig.Stats();
  CHECK(st.owner && st.pending == 0 && st.auth_failures == 0);
  CHECK(rig.verifier.calls == 1);
  CHECK(rig.r.requests.empty());  // the auth line is not a request
  // A second auth on the authenticated connection: invalidRequest, never delivered (no re-auth).
  Write(a, AuthLine(kToken, 6));
  got = ReadLine(a, 2);
  CHECK_CTX(Contains(got, "\"id\":6") && Contains(got, "\"ok\":false") && Contains(got, "\"code\":\"invalidRequest\""),
            got.c_str());
  Write(a, AuthLine(kOther, 7));  // with another token too
  got = ReadLine(a, 2);
  CHECK_CTX(Contains(got, "\"id\":7") && Contains(got, "invalidRequest"), got.c_str());
  Pump(0.05);
  CHECK(rig.r.requests.empty() && rig.Stats().owner && rig.Stats().auth_failures == 0);
  close(a);
  CHECK(WaitFor([&] { return rig.r.lost == 1; }));
}

// Each of these first lines closes the connection silently and counts one failure; a valid auth still wins after.
void TestAuthRefusedLines() {
  std::string pad512;  // a valid auth line of exactly kMaxPreAuthLine bytes without its newline
  {
    std::string base = AuthLine(kToken, 0, "\"p\":\"\",");
    size_t len = base.size() - 1;
    pad512 = AuthLine(kToken, 0, "\"p\":\"" + std::string(pbh::kMaxPreAuthLine - len, 'x') + "\",");
  }
  CHECK(pad512.size() == pbh::kMaxPreAuthLine + 1);
  std::string over = AuthLine(kToken, 0, "\"p\":\"" + std::string(pbh::kMaxPreAuthLine, 'x') + "\",");
  std::string upper = kToken;
  for (char& ch : upper) ch = static_cast<char>(toupper(ch));
  struct Row {
    const char* what;
    std::string send;
  };
  std::vector<Row> rows = {
      {"wrong token", AuthLine(kOther)},
      {"hello first", "{\"id\":1,\"op\":\"hello\"}\n"},
      {"tab op first", "{\"id\":1,\"op\":\"tab.create\",\"args\":{\"id\":\"t\"}}\n"},
      {"not json", "nope\n"},
      {"uppercase token", AuthLine(upper)},
      {"short token", AuthLine(kToken.substr(1))},
      {"extra arg", "{\"id\":0,\"op\":\"auth\",\"args\":{\"token\":\"" + kToken + "\",\"x\":\"y\"}}\n"},
      {"line over 512 B", over},
      {"512 B without a newline yet", std::string(pbh::kMaxPreAuthLine + 1, ' ')},
      {"garbage then EOF", "{\"id\""},
      {"wrong token then pipelined request", AuthLine(kOther) + "{\"id\":1,\"op\":\"hello\"}\n"},
  };
  for (const Row& row : rows) {
    Rig rig;
    int c = Connect(rig.path);
    CHECK(c >= 0);
    Write(c, row.send);
    if (std::string(row.what) == "garbage then EOF") shutdown(c, SHUT_WR);
    CHECK_CTX(ClosedSilently(c), row.what);
    close(c);
    CHECK_CTX(WaitFor([&] { return rig.Stats().auth_failures == 1 && rig.Stats().pending == 0; }), row.what);
    CHECK_CTX(rig.r.requests.empty() && rig.r.connected == 0, row.what);
    // The failure did not take the owner slot.
    int a = AuthenticatedClient(rig.path);
    CHECK_CTX(a >= 0, row.what);
    CHECK(WaitFor([&] { return rig.r.connected == 1; }));
    if (a >= 0) close(a);
    CHECK(WaitFor([&] { return rig.r.lost == 1; }));
  }
  {
    Rig rig;  // exactly 512 bytes: accepted
    int a = Connect(rig.path);
    Write(a, pad512);
    std::string got = ReadLine(a, 3);
    CHECK_CTX(got == "{\"id\":0,\"ok\":true}\n", got.c_str());
    CHECK(WaitFor([&] { return rig.r.connected == 1; }));
    close(a);
    CHECK(WaitFor([&] { return rig.r.lost == 1; }));
  }
}

void TestAuthSplitAndPipelined() {
  {
    Rig rig;  // split across two writes
    int a = Connect(rig.path);
    std::string line = AuthLine(kToken);
    Write(a, line.substr(0, 20));
    Pump(0.1);
    CHECK(rig.Stats().pending == 1 && rig.r.connected == 0);
    Write(a, line.substr(20));
    CHECK(ReadLine(a, 3) == "{\"id\":0,\"ok\":true}\n");
    CHECK(WaitFor([&] { return rig.r.connected == 1; }));
    close(a);
    CHECK(WaitFor([&] { return rig.r.lost == 1; }));
  }
  {
    // auth + a request in one write: the auth reply first, then the request's reply (sent by on_request), in order;
    // on_owner_connected runs before the request is delivered.
    std::vector<std::string> order;
    pbh::SocketServer* server = nullptr;
    pbh::SocketServer::Callbacks cbs{
        .on_owner_connected = [&] { order.push_back("connected"); },
        .on_request =
            [&](const pbh::Request& q) {
              order.push_back(q.op);
              server->SendReply(pbh::FormatReply(q.id, true, "", "", {{"op", q.op}}));
            },
        .on_owner_lost = [&](const char*) { order.push_back("lost"); },
        .on_auth_exhausted = nullptr,
    };
    Rig rig(pbh::SocketServer::kPreAuthTimeout, true, nullptr, &cbs);
    server = rig.s.get();
    int a = Connect(rig.path);
    Write(a, AuthLine(kToken, 1) + "{\"id\":2,\"op\":\"hello\"}\n{\"id\":3,\"op\":\"stats\"}\n");
    std::string got;
    CHECK(WaitFor([&] {
      got += ReadFor(a, 0.05);
      return Lines(got).size() >= 3;
    }));
    std::vector<std::string> lines = Lines(got);
    CHECK_CTX(lines.size() == 3 && lines[0] == "{\"id\":1,\"ok\":true}" && Contains(lines[1], "\"id\":2") &&
                  Contains(lines[2], "\"id\":3"),
              got.c_str());
    CHECK(order.size() >= 3 && order[0] == "connected" && order[1] == "hello" && order[2] == "stats");
    rig.s->Close();
    close(a);
    Pump(0.05);
  }
}

void TestAuthTimeout() {
  Rig rig(0.3);
  int a = Connect(rig.path);
  Write(a, "{\"id\":1,\"op\":\"hel");  // an op before auth: never answered
  CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
  CHECK(ClosedSilently(a, 3));
  double took = CFAbsoluteTimeGetCurrent() - t;
  CHECK_CTX(took >= 0.2 && took < 2.5, std::to_string(took).c_str());
  close(a);
  CHECK(WaitFor([&] { return rig.Stats().auth_failures == 1 && rig.Stats().pending == 0; }));
  int b = Connect(rig.path);  // silent, nothing sent: also timed out
  CHECK(ClosedSilently(b, 3));
  close(b);
  CHECK(WaitFor([&] { return rig.Stats().auth_failures == 2; }));
  CHECK(rig.r.requests.empty() && rig.r.connected == 0);
  // The timer of a connection that authenticated in time does not fire later.
  int c = AuthenticatedClient(rig.path);
  CHECK(c >= 0);
  Pump(0.5);
  CHECK(rig.Stats().owner && rig.Stats().auth_failures == 2);
  close(c);
  CHECK(WaitFor([&] { return rig.r.lost == 1; }));
}

void TestPendingLimit() {
  Rig rig;
  std::vector<int> squat;
  for (size_t i = 0; i < pbh::SocketServer::kMaxPending; i++) {
    squat.push_back(Connect(rig.path));
    CHECK(rig.WaitPending(i + 1));
  }
  int fifth = Connect(rig.path);  // accepted and closed: 4 already pend
  CHECK(fifth < 0 || ClosedSilently(fifth));
  if (fifth >= 0) close(fifth);
  CHECK(rig.Stats().pending == pbh::SocketServer::kMaxPending && rig.Stats().auth_failures == 0);
  // One squatter goes away (a probe): a slot frees; the daemon's connection now pends and authenticates.
  close(squat.back());
  squat.pop_back();
  CHECK(rig.WaitPending(pbh::SocketServer::kMaxPending - 1));
  int a = AuthenticatedClient(rig.path);
  CHECK(a >= 0);
  CHECK(WaitFor([&] { return rig.r.connected == 1; }));
  // The first valid auth closed every other pending connection (not failures).
  for (int fd : squat) {
    CHECK(ClosedSilently(fd));
    close(fd);
  }
  CHECK(rig.Stats().pending == 0 && rig.Stats().auth_failures == 0);
  close(a);
  CHECK(WaitFor([&] { return rig.r.lost == 1; }));
}

void TestSquatterDoesNotLockOut() {
  Rig rig;
  // A squatter connects first and sits there; another sends a wrong token. The daemon still gets in.
  int squatter = Connect(rig.path);
  CHECK(rig.WaitPending(1));
  int wrong = Connect(rig.path);
  Write(wrong, AuthLine(kOther));
  CHECK(ClosedSilently(wrong));
  close(wrong);
  int a = AuthenticatedClient(rig.path);
  CHECK(a >= 0);
  CHECK(ClosedSilently(squatter));
  close(squatter);
  CHECK(WaitFor([&] { return rig.r.connected == 1; }));
  CHECK(rig.Stats().auth_failures == 1);
  close(a);
  CHECK(WaitFor([&] { return rig.r.lost == 1; }));
}

void TestAuthExhausted() {
  int exhausted = 0;
  Recorder r;
  pbh::SocketServer::Callbacks cbs = Record(&r);
  cbs.on_auth_exhausted = [&] { exhausted++; };
  Rig rig(pbh::SocketServer::kPreAuthTimeout, true, nullptr, &cbs);
  int idle = Connect(rig.path);  // pending while the failures pile up
  CHECK(rig.WaitPending(1));
  for (int i = 0; i < pbh::SocketServer::kMaxAuthFailures; i++) {
    int c = Connect(rig.path);
    Write(c, AuthLine(kOther));
    CHECK(ClosedSilently(c));
    close(c);
  }
  CHECK(WaitFor([&] { return exhausted == 1; }));
  CHECK(ClosedSilently(idle));  // given up: pending closed too
  close(idle);
  int late = Connect(rig.path);  // even the right token is refused now
  if (late >= 0) Write(late, AuthLine(kToken));
  CHECK(late < 0 || ClosedSilently(late));
  if (late >= 0) close(late);
  Pump(0.05);
  CHECK(exhausted == 1 && r.connected == 0 && !rig.Stats().owner);
  CHECK(rig.Stats().auth_failures == static_cast<uint64_t>(pbh::SocketServer::kMaxAuthFailures));
}

void TestVerifierAndUid() {
  {
    Rig rig;
    rig.verifier.accept = false;
    int c = Connect(rig.path);
    Write(c, AuthLine(kToken));  // the right token, but the signature check already refused it
    CHECK(RefusedAsPeer(c));
    close(c);
    CHECK(WaitFor([&] { return rig.Stats().auth_failures == 1; }));
    CHECK(rig.verifier.calls == 1 && rig.r.connected == 0);
    rig.verifier.accept = true;
    int a = AuthenticatedClient(rig.path);
    CHECK(a >= 0 && rig.verifier.calls == 2);
    if (a >= 0) close(a);
    CHECK(WaitFor([&] { return rig.r.lost == 1; }));
  }
  {
    Rig rig(pbh::SocketServer::kPreAuthTimeout, false);  // no verifier (host without Team ID): token + uid only
    int a = AuthenticatedClient(rig.path);
    CHECK(a >= 0);
    if (a >= 0) close(a);
    CHECK(WaitFor([&] { return rig.r.lost == 1; }));
  }
  {
    std::atomic<int> uid_checks{0};
    Rig rig(pbh::SocketServer::kPreAuthTimeout, true, [&](pbh::SocketServer& s) {
      s.SetSameUserCheckForTesting([&](int) {
        uid_checks++;
        return false;
      });
    });
    int c = Connect(rig.path);
    Write(c, AuthLine(kToken));
    CHECK(ClosedSilently(c));
    close(c);
    CHECK(WaitFor([&] { return rig.Stats().auth_failures == 1; }));
    CHECK(uid_checks == 1 && rig.verifier.calls == 0 && rig.r.connected == 0);  // uid first, then the signature
  }
}

void TestProbeNotCounted() {
  Rig rig;
  // The launcher's liveness probe: connect + close, no byte. More probes than kMaxAuthFailures, none counted.
  for (int i = 0; i < 2 * pbh::SocketServer::kMaxAuthFailures; i++) {
    int p = Connect(rig.path);
    CHECK(p >= 0);
    CHECK(rig.WaitPending(1));
    close(p);
    CHECK(rig.WaitPending(0));
  }
  CHECK(rig.Stats().auth_failures == 0);
  int a = AuthenticatedClient(rig.path);
  CHECK(a >= 0);
  CHECK(WaitFor([&] { return rig.r.connected == 1; }));
  if (a >= 0) close(a);
  CHECK(WaitFor([&] { return rig.r.lost == 1; }));
}

void TestCloseWithPending() {
  Rig rig;
  int c = Connect(rig.path);
  CHECK(rig.WaitPending(1));
  rig.s->Close();
  CHECK(ClosedSilently(c));
  close(c);
  CHECK(rig.r.lost == 0 && rig.Stats().auth_failures == 0);
}

const std::string kMediaLine = "{\"id\":2,\"op\":\"media\"}\n";
const std::string kMediaReady = "{\"id\":2,\"ok\":true,\"result\":{\"media\":\"ready\"}}\n";

// A connected media connection (auth + `media` answered), else -1.
int MediaClient(const std::string& path) {
  int fd = Connect(path);
  if (fd < 0) return -1;
  if (!Authenticate(fd)) {
    close(fd);
    return -1;
  }
  Write(fd, kMediaLine);
  std::string got = ReadLine(fd, 3);
  if (got != kMediaReady) {
    close(fd);
    return -1;
  }
  return fd;
}

std::string MediaRec(const std::string& sid, size_t payload, uint8_t flags = 0, char fill = 'x') {
  pbh::MediaRecord r;
  r.sid = sid;
  r.flags = flags;
  r.w = 2;
  r.h = 2;
  return pbh::EncodeMediaRecord(r, std::string(payload, fill)).value_or("");
}

// Reads until `n` bytes or `seconds` (or EOF). Pumps the main run loop.
std::string ReadBytes(int fd, size_t n, double seconds, bool* eof = nullptr) {
  std::string out;
  if (eof) *eof = false;
  CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + seconds;
  while (out.size() < n && CFAbsoluteTimeGetCurrent() < end) {
    pollfd p{fd, POLLIN, 0};
    if (poll(&p, 1, 5) > 0) {
      std::string buf(1 << 16, '\0');
      ssize_t got = read(fd, buf.data(), std::min(buf.size(), n - out.size()));
      if (got <= 0) {
        if (eof) *eof = true;
        return out;
      }
      out.append(buf.data(), static_cast<size_t>(got));
    }
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.001, false);
  }
  return out;
}

using Send = pbh::SocketServer::MediaSend;

void TestMediaHandshake() {
  Rig rig;
  int a = AuthenticatedClient(rig.path);
  CHECK(a >= 0);
  CHECK(WaitFor([&] { return rig.r.connected == 1; }));
  // (j) No media connection yet.
  CHECK(rig.s->SendMedia("m1", MediaRec("m1", 10), true) == Send::NoChannel);
  CHECK(!rig.Stats().media);
  // (b) `media` on the owner connection: invalidRequest, owner kept, nothing delivered.
  Write(a, "{\"id\":9,\"op\":\"media\"}\n");
  std::string got = ReadLine(a, 2);
  CHECK_CTX(got == "{\"id\":9,\"ok\":false,\"code\":\"invalidRequest\",\"message\":\"media is a second connection\"}\n",
            got.c_str());
  Pump(0.05);
  CHECK(rig.Stats().owner && rig.r.requests.empty() && rig.r.media_ready == 0);
  // (a) Second connection: auth ok, then media ready.
  int m = Connect(rig.path);
  CHECK(m >= 0);
  CHECK(Authenticate(m));
  Pump(0.05);
  CHECK(rig.r.media_ready == 0 && !rig.Stats().media && rig.Stats().pending == 1);  // authed is not media yet
  Write(m, kMediaLine);
  got = ReadLine(m, 2);
  CHECK_CTX(got == kMediaReady, got.c_str());
  CHECK(WaitFor([&] { return rig.r.media_ready == 1; }));
  pbh::SocketServer::Stats st = rig.Stats();
  CHECK(st.media && st.pending == 0 && st.auth_failures == 0 && st.owner);
  // (f) Control lines: parsed -> on_media_control (never on_request); malformed dropped, never answered, kept.
  Write(m, "{\"id\":3,\"op\":\"keyframe\",\"args\":{\"sid\":\"m1\"}}\n");
  CHECK(WaitFor([&] { return rig.r.controls.size() == 1; }));
  CHECK(rig.r.controls.size() == 1 && rig.r.controls[0].op == "keyframe" && rig.r.controls[0].args["sid"] == "m1" &&
        rig.r.controls[0].id == 3);
  Write(m, "not json\n{\"id\":4,\"op\":\"x\",\"args\":{\"n\":1}}\n{\"id\":5,\"op\":\"stop\",");
  Pump(0.05);
  Write(m, "\"args\":{\"sid\":\"m1\"}}\r\n");
  CHECK(WaitFor([&] { return rig.r.controls.size() == 2; }));
  CHECK(rig.r.controls.size() == 2 && rig.r.controls[1].id == 5 && rig.r.controls[1].op == "stop");
  bool eof = false;
  got = ReadFor(m, 0.2, &eof);
  CHECK_CTX(got.empty() && !eof, got.c_str());
  CHECK(rig.r.requests.empty() && rig.Stats().media);
  // (g) A record is written verbatim.
  std::string rec = MediaRec("m1", 100, pbh::kMediaKeyframe);
  CHECK(!rec.empty() && rig.s->SendMedia("m1", rec, true) == Send::Queued);
  got = ReadBytes(m, rec.size(), 2);
  CHECK(got == rec);
  CHECK(WaitFor([&] { return rig.Stats().media_queued == 0; }));
  // Owner untouched by media; the auth reply sent on the media connection is not on the owner.
  got = ReadFor(a, 0.1);
  CHECK(got.empty());
  // Media EOF: on_media_lost, owner keeps running, sends refused.
  close(m);
  CHECK(WaitFor([&] { return rig.r.media_lost == 1; }));
  CHECK(rig.r.media_lost_why == "media closed the socket");
  CHECK(rig.s->SendMedia("m1", rec, true) == Send::NoChannel);
  CHECK(rig.Stats().owner && !rig.Stats().media && rig.r.lost == 0);
  // A new media connection after that one left (pipelined: auth + media + a control line in one write).
  int m2 = Connect(rig.path);
  Write(m2, AuthLine(kToken) + kMediaLine + "{\"id\":6,\"op\":\"refresh\",\"args\":{\"sid\":\"m2\"}}\n");
  got = ReadFor(m2, 0.3);
  CHECK_CTX(got == "{\"id\":0,\"ok\":true}\n" + kMediaReady, got.c_str());
  CHECK(WaitFor([&] { return rig.r.controls.size() == 3 && rig.r.media_ready == 2; }));
  CHECK(rig.r.controls.size() == 3 && rig.r.controls[2].op == "refresh");
  // Oversize control line (no newline past the cap): media dropped, owner kept.
  Write(m2, std::string(pbh::SocketServer::kMaxMediaControlLine + 1, 'x'));
  CHECK(WaitFor([&] { return rig.r.media_lost == 2; }));
  CHECK(rig.r.media_lost_why == "media control line over the limit");
  CHECK(ReadFor(m2, 1, &eof).empty() && eof);
  close(m2);
  CHECK(rig.Stats().owner && rig.r.lost == 0);
  close(a);
  CHECK(WaitFor([&] { return rig.r.lost == 1; }));
}

// (c) (d) and the other handshake failures: closed silently (beyond the auth reply), counted, owner unaffected.
void TestMediaHandshakeRefusals() {
  {
    Rig rig;  // (c) `media` before any owner: another first line
    int c = Connect(rig.path);
    Write(c, kMediaLine);
    CHECK(ClosedSilently(c));
    close(c);
    CHECK(WaitFor([&] { return rig.Stats().auth_failures == 1; }));
    CHECK(rig.r.media_ready == 0 && rig.r.connected == 0);
    // An auth + media before any owner: the auth makes the owner, `media` on it = invalidRequest.
    int a = Connect(rig.path);
    Write(a, AuthLine(kToken) + kMediaLine);
    std::string got = ReadFor(a, 0.3);
    CHECK_CTX(Contains(got, "{\"id\":0,\"ok\":true}\n") && Contains(got, "media is a second connection"), got.c_str());
    CHECK(WaitFor([&] { return rig.r.connected == 1; }));
    CHECK(rig.r.media_ready == 0 && !rig.Stats().media);
    close(a);
    CHECK(WaitFor([&] { return rig.r.lost == 1; }));
  }
  struct Row {
    const char* what;
    std::string send;
    bool authed;  // the auth reply comes first
  };
  std::vector<Row> rows = {
      {"wrong token", AuthLine(kOther), false},
      {"hello first", "{\"id\":1,\"op\":\"hello\"}\n", false},
      {"media first", kMediaLine, false},
      {"auth then hello", AuthLine(kToken) + "{\"id\":1,\"op\":\"hello\"}\n", true},
      {"auth then media with args", AuthLine(kToken) + "{\"id\":2,\"op\":\"media\",\"args\":{\"sid\":\"x\"}}\n", true},
      {"auth then auth", AuthLine(kToken) + AuthLine(kToken, 1), true},
      {"auth then not json", AuthLine(kToken) + "nope\n", true},
      {"auth then a line over 512 B", AuthLine(kToken) + std::string(pbh::kMaxPreAuthLine + 1, ' '), true},
      {"auth then EOF", AuthLine(kToken), true},
  };
  for (const Row& row : rows) {
    Rig rig;
    int a = AuthenticatedClient(rig.path);
    CHECK(WaitFor([&] { return rig.r.connected == 1; }));
    int c = Connect(rig.path);
    Write(c, row.send);
    bool eof_case = std::string(row.what) == "auth then EOF";
    if (eof_case) {
      CHECK_CTX(ReadLine(c, 2) == "{\"id\":0,\"ok\":true}\n", row.what);
      shutdown(c, SHUT_WR);
    }
    bool eof = false;
    std::string got = ReadFor(c, 1, &eof);
    std::string want = row.authed && !eof_case ? "{\"id\":0,\"ok\":true}\n" : "";
    CHECK_CTX(eof && got == want, (std::string(row.what) + ": " + got).c_str());
    close(c);
    CHECK_CTX(WaitFor([&] { return rig.Stats().auth_failures == 1 && rig.Stats().pending == 0; }), row.what);
    CHECK_CTX(rig.r.media_ready == 0 && !rig.Stats().media && rig.Stats().owner && rig.r.lost == 0, row.what);
    CHECK_CTX(rig.r.requests.empty() && rig.r.controls.empty(), row.what);
    // The candidate slot is free again: a valid media connection follows.
    int m = MediaClient(rig.path);
    CHECK_CTX(m >= 0, row.what);
    CHECK(WaitFor([&] { return rig.r.media_ready == 1; }));
    if (m >= 0) close(m);
    CHECK(WaitFor([&] { return rig.r.media_lost == 1; }));
    close(a);
    CHECK(WaitFor([&] { return rig.r.lost == 1; }));
  }
  {
    Rig rig(0.3);  // a candidate that authenticates but never sends `media`: closed at the pre-auth timeout
    int a = AuthenticatedClient(rig.path);
    CHECK(WaitFor([&] { return rig.r.connected == 1; }));
    int c = Connect(rig.path);
    CHECK(Authenticate(c));
    CHECK(ClosedSilently(c, 3));
    close(c);
    CHECK(WaitFor([&] { return rig.Stats().auth_failures == 1 && rig.Stats().pending == 0; }));
    int idle = Connect(rig.path);  // nothing sent: timed out too
    CHECK(ClosedSilently(idle, 3));
    close(idle);
    CHECK(WaitFor([&] { return rig.Stats().auth_failures == 2; }));
    CHECK(rig.Stats().owner && rig.r.lost == 0);
    // Promoted in time: its timer does not fire later.
    int m = MediaClient(rig.path);
    CHECK(m >= 0);
    Pump(0.5);
    CHECK(rig.Stats().media && rig.Stats().auth_failures == 2 && rig.r.media_lost == 0);
    if (m >= 0) close(m);
    CHECK(WaitFor([&] { return rig.r.media_lost == 1; }));
    close(a);
    CHECK(WaitFor([&] { return rig.r.lost == 1; }));
  }
  {
    Rig rig;  // the verifier and uid checks apply to the candidate too
    int a = AuthenticatedClient(rig.path);
    CHECK(WaitFor([&] { return rig.r.connected == 1; }));
    rig.verifier.accept = false;
    int c = Connect(rig.path);
    Write(c, AuthLine(kToken));
    CHECK(RefusedAsPeer(c));
    close(c);
    CHECK(WaitFor([&] { return rig.Stats().auth_failures == 1; }));
    CHECK(rig.verifier.calls == 2 && !rig.Stats().media && rig.Stats().owner);
    close(a);
    CHECK(WaitFor([&] { return rig.r.lost == 1; }));
  }
}

// While owned, failed candidates are counted and logged but never exhaust: the host must not quit because of a probe.
void TestOwnedHostIgnoresAuthExhaustion() {
  int exhausted = 0;
  Recorder r;
  pbh::SocketServer::Callbacks cbs = Record(&r);
  cbs.on_auth_exhausted = [&] { exhausted++; };
  Rig rig(pbh::SocketServer::kPreAuthTimeout, true, nullptr, &cbs);
  int a = AuthenticatedClient(rig.path);
  CHECK(WaitFor([&] { return r.connected == 1; }));
  int m = MediaClient(rig.path);
  CHECK(m >= 0);
  CHECK(WaitFor([&] { return r.media_ready == 1; }));
  const int failures = pbh::SocketServer::kMaxAuthFailures + 2;
  for (int i = 0; i < failures; i++) {  // wrong token each (the media slot is replaceable, so each is a candidate)
    int c = Connect(rig.path);
    Write(c, AuthLine(kOther));
    CHECK(ClosedSilently(c));
    close(c);
  }
  CHECK(WaitFor([&] { return rig.Stats().auth_failures == static_cast<uint64_t>(failures) && rig.Stats().pending == 0; }));
  Pump(0.1);
  CHECK(exhausted == 0 && rig.Stats().owner && rig.Stats().media && r.lost == 0 && r.media_lost == 0);
  std::string rec = MediaRec("s", 64);  // owner and media still work
  CHECK(rig.s->SendMedia("s", rec, true) == Send::Queued);
  CHECK(ReadBytes(m, rec.size(), 2) == rec);
  Write(a, "{\"id\":3,\"op\":\"hello\"}\n");
  CHECK(WaitFor([&] { return !r.requests.empty(); }));
  // A later legitimate candidate is still accepted (and replaces the media connection).
  int m2 = MediaClient(rig.path);
  CHECK(m2 >= 0);
  CHECK(WaitFor([&] { return r.media_ready == 2; }));
  CHECK(exhausted == 0 && rig.Stats().owner);
  close(m);
  if (m2 >= 0) close(m2);
  close(a);
  CHECK(WaitFor([&] { return r.lost == 1; }));
}

// (k) One candidate while owned; (e) replacement; (i) owner EOF closes media.
void TestMediaCandidateReplaceOwnerLoss() {
  Rig rig;
  int a = AuthenticatedClient(rig.path);
  CHECK(WaitFor([&] { return rig.r.connected == 1; }));
  int cand = Connect(rig.path);
  CHECK(rig.WaitPending(1));
  for (int i = 0; i < 3; i++) {  // a 3rd, 4th, 5th connection while owner + candidate: closed at once, not counted
    int x = Connect(rig.path);
    CHECK(x < 0 || ClosedSilently(x, 1));
    if (x >= 0) close(x);
  }
  CHECK(rig.Stats().pending == 1 && rig.Stats().auth_failures == 0);
  // The pending candidate still completes.
  CHECK(Authenticate(cand));
  Write(cand, kMediaLine);
  CHECK(ReadLine(cand, 2) == kMediaReady);
  CHECK(WaitFor([&] { return rig.r.media_ready == 1; }));
  int m1 = cand;
  // (e) A second media connection replaces the first.
  std::string rec = MediaRec("s", 64);
  CHECK(rig.s->SendMedia("s", rec, true) == Send::Queued);
  CHECK(ReadBytes(m1, rec.size(), 2) == rec);
  int m2 = Connect(rig.path);
  CHECK(m2 >= 0 && Authenticate(m2));
  Write(m2, kMediaLine);
  // Read the ready reply without running the main queue: until main has seen the replacement (old connection's
  // on_media_lost, then ready), a record (an old session's frame, main queue) is NoChannel, never on the new one.
  std::string ready;
  CFAbsoluteTime until = CFAbsoluteTimeGetCurrent() + 3;
  while (!Contains(ready, "\n") && CFAbsoluteTimeGetCurrent() < until) {
    pollfd p{m2, POLLIN, 0};
    char ch;
    if (poll(&p, 1, 50) > 0 && read(m2, &ch, 1) == 1) ready += ch;
  }
  CHECK(ready == kMediaReady);
  CHECK(rig.Stats().media);  // a barrier: the reply is written before the old connection is closed, same queue (#1698)
  CHECK(rig.s->SendMedia("s", rec, true) == Send::NoChannel);
  bool eof = false;
  CHECK(ReadFor(m1, 1, &eof).empty() && eof);
  close(m1);
  CHECK(WaitFor([&] { return rig.r.media_lost == 1 && rig.r.media_ready == 2; }));
  CHECK(rig.r.media_lost_why == "replaced");
  CHECK(rig.Stats().media && rig.Stats().owner && rig.r.lost == 0);
  CHECK(rig.s->SendMedia("s", rec, true) == Send::Queued);
  CHECK(ReadBytes(m2, rec.size(), 2) == rec);
  // While media is live another candidate may pend again (a future replacement).
  int x = Connect(rig.path);
  CHECK(rig.WaitPending(1));
  // (i) Owner EOF: media and the candidate are closed too.
  close(a);
  CHECK(WaitFor([&] { return rig.r.lost == 1 && rig.r.media_lost == 2; }));
  CHECK(rig.r.media_lost_why == "owner lost");
  CHECK(ReadFor(m2, 1, &eof).empty() && eof);
  CHECK(ClosedSilently(x));
  close(m2);
  close(x);
  CHECK(!rig.Stats().media && rig.Stats().pending == 0);
  CHECK(rig.s->SendMedia("s", rec, true) == Send::NoChannel);
}

// (g) per-sid 2 MiB: Lost once then Dropped, a keyframe after the drain readmits; other sids unaffected; Forget.
void TestMediaBacklog() {
  Rig rig;
  int a = AuthenticatedClient(rig.path);
  CHECK(WaitFor([&] { return rig.r.connected == 1; }));
  int m = MediaClient(rig.path);
  CHECK(m >= 0);
  CHECK(WaitFor([&] { return rig.r.media_ready == 1; }));
  // The peer does not read. 512 KiB records: three fit 2 MiB, the fourth crosses it.
  std::vector<std::string> recs;
  for (char c : {'1', '2', '3', '4'}) recs.push_back(MediaRec("a", 512 << 10, pbh::kMediaKeyframe, c));
  CHECK(rig.s->SendMedia("a", recs[0], true) == Send::Queued);
  CHECK(rig.s->SendMedia("a", recs[1], false) == Send::Queued);
  CHECK(rig.s->SendMedia("a", recs[2], false) == Send::Queued);
  CHECK(rig.s->SendMedia("a", recs[3], false) == Send::Lost);
  CHECK(rig.s->SendMedia("a", recs[3], false) == Send::Dropped);
  CHECK(rig.s->SendMedia("a", recs[3], true) == Send::Lost);  // a keyframe that does not fit: lost again
  std::string b = MediaRec("b", 100, 0, 'b');
  CHECK(rig.s->SendMedia("b", b, false) == Send::Queued);  // another viewer unaffected
  pbh::SocketServer::Stats st = rig.Stats();
  CHECK(st.media_dropped == 3 && st.media_queued == 3 * recs[0].size() + b.size());
  // Drain: the three records then b, whole and in order.
  std::string want = recs[0] + recs[1] + recs[2] + b;
  std::string got = ReadBytes(m, want.size(), 5);
  CHECK_CTX(got == want, std::to_string(got.size()).c_str());
  CHECK(WaitFor([&] { return rig.Stats().media_queued == 0; }));
  // Drained but lost until a keyframe.
  std::string p = MediaRec("a", 10, 0, 'p');
  CHECK(rig.s->SendMedia("a", p, false) == Send::Dropped);
  std::string k = MediaRec("a", 10, pbh::kMediaKeyframe, 'k');
  CHECK(rig.s->SendMedia("a", k, true) == Send::Queued);
  CHECK(rig.s->SendMedia("a", p, false) == Send::Queued);
  got = ReadBytes(m, k.size() + p.size(), 2);
  CHECK(got == k + p);
  CHECK(WaitFor([&] { return rig.Stats().media_queued == 0; }));
  // ForgetMediaSid: queued records of that sid go (the front one stays whole once it has started on the wire).
  std::string c1 = MediaRec("c", 512 << 10, pbh::kMediaKeyframe, 'c');
  std::string c2 = MediaRec("c", 512 << 10, 0, 'C');
  std::string d = MediaRec("d", 50, 0, 'd');
  CHECK(rig.s->SendMedia("c", c1, true) == Send::Queued);
  CHECK(rig.s->SendMedia("c", c2, false) == Send::Queued);
  CHECK(rig.s->SendMedia("d", d, false) == Send::Queued);
  Pump(0.3);  // nothing reads yet: c1 (512 KiB) is partly written, so it is the started front
  rig.s->ForgetMediaSid("c");
  CHECK(rig.Stats().media_queued == d.size());
  got = ReadBytes(m, c1.size() + d.size(), 5);
  CHECK_CTX(got == c1 + d, std::to_string(got.size()).c_str());
  got = ReadFor(m, 0.2);
  CHECK(got.empty());
  CHECK(WaitFor([&] { return rig.Stats().media_queued == 0; }));
  CHECK(rig.r.media_lost == 0 && rig.Stats().media);
  close(m);
  CHECK(WaitFor([&] { return rig.r.media_lost == 1; }));
  close(a);
  CHECK(WaitFor([&] { return rig.r.lost == 1; }));
}

// An ended record, once written whole, forgets its sid's backlog entry (bounded per connection); frames keep theirs.
void TestMediaEndedForgetsSid() {
  Rig rig;
  int a = AuthenticatedClient(rig.path);
  CHECK(WaitFor([&] { return rig.r.connected == 1; }));
  int m = MediaClient(rig.path);
  CHECK(m >= 0);
  CHECK(WaitFor([&] { return rig.r.media_ready == 1; }));
  std::string f = MediaRec("e", 100, pbh::kMediaKeyframe, 'f');
  std::string g = MediaRec("g", 100, pbh::kMediaKeyframe, 'g');
  CHECK(rig.s->SendMedia("e", f, true) == Send::Queued);
  CHECK(rig.s->SendMedia("g", g, true) == Send::Queued);
  CHECK(ReadBytes(m, f.size() + g.size(), 2) == f + g);
  CHECK(WaitFor([&] { return rig.Stats().media_queued == 0; }));
  CHECK(rig.Stats().media_sids == 2);
  std::string end = MediaRec("e", 9, pbh::kMediaEnded, 'x');
  CHECK(rig.s->SendMedia("e", end, true) == Send::Queued);
  CHECK(ReadBytes(m, end.size(), 2) == end);
  CHECK(WaitFor([&] { return rig.Stats().media_sids == 1; }));  // g stays
  // A lost sid's ended record (admitted as a keyframe) clears its lost state with the entry.
  std::vector<std::string> big;
  for (char c : {'1', '2', '3', '4', '5'}) big.push_back(MediaRec("h", 512 << 10, 0, c));
  bool lost = false;
  std::string want;
  for (const std::string& b : big) {
    Send r = rig.s->SendMedia("h", b, false);
    lost = lost || r == Send::Lost;
    if (r == Send::Queued) want += b;
  }
  CHECK(lost);
  std::string hend = MediaRec("h", 9, pbh::kMediaEnded, 'y');
  CHECK(rig.s->SendMedia("h", hend, true) == Send::Queued);
  want += hend;
  std::string got = ReadBytes(m, want.size(), 5);
  CHECK(got.size() == want.size() && got.substr(got.size() - hend.size()) == hend);
  CHECK(WaitFor([&] { return rig.Stats().media_sids == 1 && rig.Stats().media_queued == 0; }));
  // More than 2 MiB still queued on a sid (nothing read), then its ended record: admitted past the per-sid limit
  // (only the 64 MiB connection cap applies), so the daemon learns the session ended.
  std::string q1 = MediaRec("q", pbh::kMediaLostAt, pbh::kMediaKeyframe, 'q');
  std::string qend = MediaRec("q", 9, pbh::kMediaEnded, 'z');
  CHECK(rig.s->SendMedia("q", q1, true) == Send::Queued);
  CHECK(rig.s->SendMedia("q", qend, false) == Send::Queued);
  got = ReadBytes(m, q1.size() + qend.size(), 5);
  CHECK(got.size() == q1.size() + qend.size() && got.substr(got.size() - qend.size()) == qend);
  CHECK(WaitFor([&] { return rig.Stats().media_sids == 1 && rig.Stats().media_queued == 0; }));
  close(m);
  CHECK(WaitFor([&] { return rig.r.media_lost == 1; }));
  close(a);
}

// ForgetMediaSid with a front record that may not have started: it goes whole or stays whole, never half.
void TestForgetMediaSidFrontNotStarted() {
  Rig rig;
  int a = AuthenticatedClient(rig.path);
  CHECK(WaitFor([&] { return rig.r.connected == 1; }));
  int m = MediaClient(rig.path);
  CHECK(m >= 0);
  CHECK(WaitFor([&] { return rig.r.media_ready == 1; }));
  std::string d = MediaRec("d", 50, 0, 'd');
  for (int i = 0; i < 20; i++) {
    std::string c = MediaRec("c", 512 << 10, pbh::kMediaKeyframe, 'c');
    CHECK(rig.s->SendMedia("c", c, true) == Send::Queued);
    rig.s->ForgetMediaSid("c");  // races the flush: either not started (dropped) or started (whole)
    CHECK(rig.s->SendMedia("d", d, false) == Send::Queued);
    std::string got = ReadFor(m, 0.3);
    CHECK_CTX(got == d || got == c + d, std::to_string(got.size()).c_str());
    CHECK(WaitFor([&] { return rig.Stats().media_queued == 0; }));
  }
  CHECK(rig.r.media_lost == 0 && rig.Stats().media);
  close(m);
  close(a);
  CHECK(WaitFor([&] { return rig.r.lost == 1; }));
}

// (h) Past 64 MiB queued in all, the media connection is dropped; the owner stays.
void TestMediaConnectionCap() {
  Rig rig;
  int a = AuthenticatedClient(rig.path);
  CHECK(WaitFor([&] { return rig.r.connected == 1; }));
  int m = MediaClient(rig.path);
  CHECK(m >= 0);
  CHECK(WaitFor([&] { return rig.r.media_ready == 1; }));
  int queued = 0;
  Send last = Send::Queued;
  for (int i = 0; i < 40 && last == Send::Queued; i++) {
    std::string sid = "s" + std::to_string(i);
    last = rig.s->SendMedia(sid, MediaRec(sid, pbh::kMediaLostAt, pbh::kMediaKeyframe), true);
    if (last == Send::Queued) queued++;
  }
  CHECK_CTX(last == Send::Dropped && queued >= 31 && queued <= 33, std::to_string(queued).c_str());
  CHECK(WaitFor([&] { return rig.r.media_lost == 1; }, 5));
  CHECK(rig.r.media_lost_why == "backlog");
  CHECK(rig.s->SendMedia("s0", MediaRec("s0", 10), true) == Send::NoChannel);
  bool eof = false;
  CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + 5;
  while (!eof && CFAbsoluteTimeGetCurrent() < end) ReadFor(m, 0.2, &eof);  // whatever was on the wire, then EOF
  CHECK(eof);
  close(m);
  pbh::SocketServer::Stats st = rig.Stats();
  CHECK(!st.media && st.media_queued == 0 && st.owner && rig.r.lost == 0);
  // The owner still works and a new media connection can start fresh.
  Write(a, "{\"id\":1,\"op\":\"hello\"}\n");
  CHECK(WaitFor([&] { return rig.r.requests.size() == 1; }));
  int m2 = MediaClient(rig.path);
  CHECK(m2 >= 0);
  CHECK(WaitFor([&] { return rig.r.media_ready == 2; }));
  std::string rec = MediaRec("s0", 10);
  CHECK(rig.s->SendMedia("s0", rec, true) == Send::Queued);
  CHECK(ReadBytes(m2, rec.size(), 2) == rec);
  close(m2);
  CHECK(WaitFor([&] { return rig.r.media_lost == 2; }));
  close(a);
  CHECK(WaitFor([&] { return rig.r.lost == 1; }));
}

// SendMedia from many threads at once while the peer reads: every queued record arrives whole (no interleaving).
void TestMediaConcurrentSenders() {
  Rig rig;
  int a = AuthenticatedClient(rig.path);
  CHECK(WaitFor([&] { return rig.r.connected == 1; }));
  int m = MediaClient(rig.path);
  CHECK(m >= 0);
  CHECK(WaitFor([&] { return rig.r.media_ready == 1; }));
  std::atomic<size_t> sent_bytes{0};
  std::atomic<size_t>* sent = &sent_bytes;
  pbh::SocketServer* server = rig.s.get();
  dispatch_group_t group = dispatch_group_create();
  for (int t = 0; t < 4; t++) {
    dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      std::string sid = "t" + std::to_string(t);
      for (int i = 0; i < 50; i++) {
        std::string rec = MediaRec(sid, 1000 + static_cast<size_t>(i), 0, static_cast<char>('a' + t));
        size_t n = rec.size();
        if (server->SendMedia(sid, std::move(rec), true) == Send::Queued) *sent += n;
      }
    });
  }
  std::string got;
  CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + 5;
  while (dispatch_group_wait(group, DISPATCH_TIME_NOW) != 0 && CFAbsoluteTimeGetCurrent() < end) got += ReadFor(m, 0.01);
  got += ReadBytes(m, sent_bytes.load() - got.size(), 3);
  CHECK_CTX(got.size() == sent_bytes.load(), (std::to_string(got.size()) + " vs " + std::to_string(sent_bytes.load())).c_str());
  // Split into records: each decodes and holds one thread's fill byte only.
  size_t pos = 0, records = 0;
  bool whole = true;
  while (pos + 4 <= got.size()) {
    size_t len = (static_cast<size_t>(static_cast<unsigned char>(got[pos])) << 24) |
                 (static_cast<size_t>(static_cast<unsigned char>(got[pos + 1])) << 16) |
                 (static_cast<size_t>(static_cast<unsigned char>(got[pos + 2])) << 8) |
                 static_cast<size_t>(static_cast<unsigned char>(got[pos + 3]));
    if (pos + 4 + len > got.size()) break;
    pbh::MediaRecord r;
    std::string_view payload;
    std::string_view view(got);
    if (!pbh::DecodeMediaRecord(view.substr(pos, 4 + len), &r, &payload) || payload.empty() ||
        payload.find_first_not_of(payload[0]) != std::string_view::npos ||
        r.sid != "t" + std::to_string(payload[0] - 'a')) {
      whole = false;
    }
    pos += 4 + len;
    records++;
  }
  CHECK(whole && pos == got.size() && records > 0);
  close(m);
  CHECK(WaitFor([&] { return rig.r.media_lost == 1; }));
  close(a);
  CHECK(WaitFor([&] { return rig.r.lost == 1; }));
}

// FlushMedia writes under media_mu on the server queue; GetStats takes the queue (dispatch_sync) then media_mu, and
// SendMedia/ForgetMediaSid take media_mu from any thread: no path holds media_mu while waiting for the queue, so
// stats from the main thread while senders flood a slowly read media connection (EAGAIN, write source) never block.
void TestStatsWhileMediaFlushes() {
  Rig rig;
  int a = AuthenticatedClient(rig.path);
  CHECK(WaitFor([&] { return rig.r.connected == 1; }));
  int m = MediaClient(rig.path);
  CHECK(m >= 0);
  CHECK(WaitFor([&] { return rig.r.media_ready == 1; }));
  pbh::SocketServer* server = rig.s.get();
  std::atomic<bool> stop{false};
  std::atomic<bool>* stopping = &stop;
  dispatch_group_t group = dispatch_group_create();
  for (int t = 0; t < 3; t++) {
    dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      std::string sid = "s" + std::to_string(t);
      for (int i = 0; !stopping->load() && i < 4000; i++) {
        server->SendMedia(sid, MediaRec(sid, 16 << 10, 0, 'x'), i % 50 == 0);
        if (i % 100 == 99) server->ForgetMediaSid(sid);
      }
    });
  }
  int stats = 0;
  size_t got = 0;
  CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + 1.5;
  while (CFAbsoluteTimeGetCurrent() < end) {
    pbh::SocketServer::Stats st = server->GetStats();
    stats += st.media ? 1 : 0;
    got += ReadFor(m, 0.002).size();  // slow reader: the server keeps hitting EAGAIN
  }
  stop = true;
  CHECK(dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 10 * static_cast<int64_t>(NSEC_PER_SEC))) == 0);
  CHECK_CTX(stats > 50, std::to_string(stats).c_str());
  CHECK(got > 0);
  close(m);
  CHECK(WaitFor([&] { return rig.r.media_lost == 1; }));
  close(a);
  CHECK(WaitFor([&] { return rig.r.lost == 1; }));
}

}  // namespace

int main() {
  @autoreleasepool {
    TestBindRules();
    TestOwnerLifecycle();
    TestOversizedLines();
    TestNonCdpLineCap();
    TestOutputBudget();
    TestAcceptBackoff();
    TestAuthOk();
    TestAuthRefusedLines();
    TestAuthSplitAndPipelined();
    TestAuthTimeout();
    TestPendingLimit();
    TestSquatterDoesNotLockOut();
    TestAuthExhausted();
    TestVerifierAndUid();
    TestProbeNotCounted();
    TestCloseWithPending();
    TestMediaHandshake();
    TestMediaHandshakeRefusals();
    TestOwnedHostIgnoresAuthExhaustion();
    TestMediaCandidateReplaceOwnerLoss();
    TestMediaBacklog();
    TestMediaEndedForgetsSid();
    TestForgetMediaSidFrontNotStarted();
    TestMediaConnectionCap();
    TestMediaConcurrentSenders();
    TestStatsWhileMediaFlushes();
  }
  return pbh_test::TestExit("socket");
}
