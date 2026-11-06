// Tests for pbh::SocketServer (socket_server.h) with real Unix sockets: run dir and socket modes, one owner for
// life, refused extra connections, line splitting, malformed and oversized lines, the output budget (events shed,
// replies kept, owner dropped only past the hard cap), inode-checked unlink, accept() backoff on EMFILE.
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

#include <cstring>
#include <functional>
#include <string>
#include <vector>

#include "../src/protocol.h"
#include "../src/socket_server.h"
#include "test_main.h"

namespace {

struct Recorder {
  int connected = 0;
  int lost = 0;
  std::string lost_why;
  std::vector<pbh::Request> requests;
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

void TestBindRules() {
  std::string open = TempDir(0755);
  std::string error;
  {
    pbh::SocketServer s;
    CHECK(!s.Bind(open + "/s.sock", &error));
    CHECK_CTX(Contains(error, "0700"), error.c_str());
    CHECK(access((open + "/s.sock").c_str(), F_OK) != 0);
  }
  {
    pbh::SocketServer s;
    CHECK(!s.Bind("relative.sock", &error));
  }
  std::string dir = TempDir(0700);
  std::string link = open + "/link";
  CHECK(symlink(dir.c_str(), link.c_str()) == 0);
  {
    pbh::SocketServer s;
    CHECK(!s.Bind(link + "/s.sock", &error));  // the run dir itself is a link
  }
  // An existing path is never replaced.
  std::string taken = dir + "/taken.sock";
  FILE* f = fopen(taken.c_str(), "w");
  if (f) fclose(f);
  {
    pbh::SocketServer s;
    CHECK(!s.Bind(taken, &error));
    CHECK(access(taken.c_str(), F_OK) == 0);
  }
  // Created 0600, removed by Close.
  std::string path = dir + "/s.sock";
  {
    pbh::SocketServer s;
    CHECK(s.Bind(path, &error));
    struct stat st{};
    CHECK(lstat(path.c_str(), &st) == 0 && S_ISSOCK(st.st_mode) && (st.st_mode & 0777) == 0600);
    s.Close();
    CHECK(access(path.c_str(), F_OK) != 0);
    s.Close();  // idempotent
  }
  // Close unlinks only our inode: a file put in its place survives.
  {
    pbh::SocketServer s;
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
  pbh::SocketServer s;
  CHECK(s.Bind(path, &error));
  s.Start(Record(&r));
  int a = Connect(path);
  CHECK(a >= 0);
  CHECK(WaitFor([&] { return r.connected == 1; }));

  // Second connection while owned: accepted and closed at once.
  int b = Connect(path);
  bool eof = false;
  if (b >= 0) ReadFor(b, 1, &eof);
  CHECK(b < 0 || eof);
  if (b >= 0) close(b);
  CHECK(r.connected == 1);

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

  // Owner leaves: reported once; later connections are refused too.
  close(a);
  CHECK(WaitFor([&] { return r.lost == 1; }));
  int c = Connect(path);
  eof = false;
  if (c >= 0) ReadFor(c, 1, &eof);
  CHECK(c < 0 || eof);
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
    pbh::SocketServer s(limits);
    CHECK(s.Bind(path, &error));
    s.Start(Record(&r));
    int a = Connect(path);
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

void TestOutputBudget() {
  std::string dir = TempDir(0700);
  std::string path = dir + "/s.sock";
  std::string error;
  pbh::SocketLimits limits;
  limits.output = {64 << 10, 1 << 20, 8 << 10};
  {
    // An owner that stops reading: events are shed, replies kept, one events.dropped once it reads again.
    Recorder r;
    pbh::SocketServer s(limits);
    CHECK(s.Bind(path, &error));
    s.Start(Record(&r));
    int a = Connect(path);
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
    pbh::SocketServer s(limits);
    CHECK(s.Bind(path, &error));
    s.Start(Record(&r));
    int a = Connect(path);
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
  pbh::SocketServer s;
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
    client = Connect(path);  // descriptors back: the next connection becomes the owner
  }
  CHECK(WaitFor([&] { return r.connected == 1; }));
  CHECK(s.GetStats().accept_errors == errors);  // no failures once descriptors are back
  close(client);
  CHECK(WaitFor([&] { return r.lost == 1; }));
  s.Close();
  rmdir(dir.c_str());
}

}  // namespace

int main() {
  @autoreleasepool {
    TestBindRules();
    TestOwnerLifecycle();
    TestOversizedLines();
    TestOutputBudget();
    TestAcceptBackoff();
  }
  return pbh_test::TestExit("socket");
}
