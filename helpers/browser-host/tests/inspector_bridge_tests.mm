// Tests for pbh::InspectorBridge (inspector_bridge.h) with real loopback TCP: lazy listener on 127.0.0.1, handshake
// (101 + accept key), frames both ways (fragmented in, ping -> pong, large out), wrong / malformed / oversized / reused /
// revoked paths and a stalled handshake closed without a byte, pending cap, frontend close/EOF/protocol error ->
// on_closed with the Open generation, Close and CloseAll silent, reopen = new secret + generation.
// Callbacks arrive on the main queue: the tests spin the main run loop.
#import <Foundation/Foundation.h>

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>

#include <functional>
#include <string>
#include <vector>

#include "../src/inspector_bridge.h"
#include "../src/inspector_secret.h"
#include "../src/ws_codec.h"
#include "test_main.h"

namespace {

struct Recorder {
  struct Msg {
    std::string surface;
    uint64_t gen;
    std::string text;
  };
  std::vector<Msg> messages;
  struct Closed {
    std::string surface;
    uint64_t gen;
    std::string why;
  };
  std::vector<Closed> closed;
};

pbh::InspectorBridge::Callbacks Record(Recorder* r) {
  return {
      .on_message = [r](const std::string& s, uint64_t g, std::string m) { r->messages.push_back({s, g, std::move(m)}); },
      .on_closed = [r](const std::string& s, uint64_t g, const char* why) { r->closed.push_back({s, g, why}); },
  };
}

void Pump(double seconds) {
  CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + seconds;
  while (CFAbsoluteTimeGetCurrent() < end) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, false);
}

bool WaitFor(const std::function<bool()>& done, double seconds = 3) {
  CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + seconds;
  while (CFAbsoluteTimeGetCurrent() < end) {
    if (done()) return true;
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, false);
  }
  return done();
}

int Connect(int port) {
  int fd = socket(AF_INET, SOCK_STREAM, 0);
  int on = 1;
  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
  sockaddr_in a{};
  a.sin_family = AF_INET;
  a.sin_port = htons(static_cast<uint16_t>(port));
  a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  if (connect(fd, reinterpret_cast<sockaddr*>(&a), sizeof a) != 0) {
    close(fd);
    return -1;
  }
  return fd;
}

void WriteAll(int fd, const std::string& s) {
  size_t off = 0;
  while (off < s.size()) {
    ssize_t w = write(fd, s.data() + off, s.size() - off);
    if (w <= 0) return;
    off += static_cast<size_t>(w);
  }
}

// Reads until `want` bytes arrived, EOF, or the timeout. *eof = the peer closed.
std::string ReadSome(int fd, size_t want, double seconds, bool* eof) {
  std::string out;
  *eof = false;
  CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + seconds;
  while (out.size() < want && CFAbsoluteTimeGetCurrent() < end) {
    // The bridge's callbacks need the main run loop; poll briefly and pump between reads.
    pollfd p{fd, POLLIN, 0};
    if (poll(&p, 1, 5) > 0) {
      char buf[65536];
      ssize_t n = read(fd, buf, sizeof buf);
      if (n == 0 || (n < 0 && errno != EINTR && errno != EAGAIN)) {
        *eof = true;
        break;
      }
      if (n > 0) out.append(buf, static_cast<size_t>(n));
    }
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.001, false);
  }
  return out;
}

// True when the server closes the connection without sending a single byte.
bool ClosedSilently(int fd, double seconds = 3) {
  bool eof = false;
  std::string got = ReadSome(fd, 1, seconds, &eof);
  return eof && got.empty();
}

std::string Head(const std::string& path) {
  return "GET " + path + " HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
         "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n";
}

std::string Masked(uint8_t first, const std::string& payload) {
  std::string f;
  f += static_cast<char>(first);
  size_t n = payload.size();
  if (n < 126) {
    f += static_cast<char>(0x80 | n);
  } else if (n < 65536) {
    f += static_cast<char>(0x80 | 126);
    f += static_cast<char>(n >> 8);
    f += static_cast<char>(n & 0xff);
  } else {
    f += static_cast<char>(0x80 | 127);
    for (int i = 7; i >= 0; i--) f += static_cast<char>((static_cast<uint64_t>(n) >> (i * 8)) & 0xff);
  }
  const char key[4] = {1, 2, 3, 4};
  f.append(key, 4);
  for (size_t i = 0; i < n; i++) f += static_cast<char>(payload[i] ^ key[i % 4]);
  return f;
}

// Opens a websocket on `path`; returns the fd after the 101 (or -1).
int Upgrade(int port, const std::string& path) {
  int fd = Connect(port);
  if (fd < 0) return -1;
  WriteAll(fd, Head(path));
  bool eof = false;
  std::string want = pbh::WsAcceptResponse("dGhlIHNhbXBsZSBub25jZQ==");
  std::string got = ReadSome(fd, want.size(), 3, &eof);
  if (got != want) {
    close(fd);
    return -1;
  }
  return fd;
}

void Fill(uint8_t* bytes, size_t n) {
  static uint8_t next = 1;
  for (size_t i = 0; i < n; i++) bytes[i] = next++;
}

void TestHandshakeAndFrames() {
  Recorder r;
  pbh::InspectorBridge b(Record(&r), Fill);
  CHECK(!b.GetStats().listening);  // lazy
  auto t = b.Open("t1#inspector");
  CHECK(t && t->port > 0 && t->gen > 0 && t->path.rfind("/inspector/", 0) == 0 && t->path.size() == 11 + 32);
  CHECK(b.GetStats().listening);
  int fd = Upgrade(t->port, t->path);
  CHECK(fd >= 0);
  CHECK(WaitFor([&] { return b.GetStats().connected == 1; }));
  // Fragmented text + a ping in between; the pong comes back.
  WriteAll(fd, Masked(0x01, "{\"id\":1,") + Masked(0x89, "hi") + Masked(0x80, "\"method\":\"DOM.enable\"}"));
  CHECK(WaitFor([&] { return r.messages.size() == 1; }));
  CHECK(r.messages.size() == 1 && r.messages[0].surface == "t1#inspector" && r.messages[0].gen == t->gen &&
        r.messages[0].text == "{\"id\":1,\"method\":\"DOM.enable\"}");
  bool eof = false;
  std::string pong = ReadSome(fd, 4, 3, &eof);
  CHECK(pong == pbh::WsFrame(pbh::WsOpcode::Pong, "hi"));
  // Out: a large message arrives whole, unmasked.
  std::string big(300000, 'x');
  b.Send("t1#inspector", big);
  b.Send("nobody#inspector", "dropped");
  std::string want = pbh::WsFrame(pbh::WsOpcode::Text, big);
  std::string got = ReadSome(fd, want.size(), 5, &eof);
  CHECK(got == want);
  // Frontend closes: on_closed with the generation, once.
  WriteAll(fd, Masked(0x88, ""));
  CHECK(WaitFor([&] { return r.closed.size() == 1; }));
  CHECK(r.closed.size() == 1 && r.closed[0].surface == "t1#inspector" && r.closed[0].gen == t->gen);
  CHECK(WaitFor([&] { return b.GetStats().connected == 0; }));
  close(fd);
  // The used path is gone (accepted once).
  int again = Connect(t->port);
  WriteAll(again, Head(t->path));
  CHECK(ClosedSilently(again));
  close(again);
  CHECK(b.GetStats().accepted == 1 && b.GetStats().refused == 1);
}

void TestRefusals() {
  Recorder r;
  pbh::InspectorBridge b(Record(&r), Fill, 0.3);
  auto t = b.Open("t1#inspector");
  CHECK(t);
  std::string wrong = t->path;
  wrong.back() = wrong.back() == '0' ? '1' : '0';
  std::vector<std::string> heads = {Head(wrong), Head("/json"), Head("/json/version"), Head(t->path + "?x"),
                                    "garbage\r\n\r\n", "GET " + t->path + " HTTP/1.1\r\n\r\n",
                                    Head(t->path).substr(0, 20) + std::string(9000, 'a')};
  for (const std::string& h : heads) {
    int fd = Connect(t->port);
    WriteAll(fd, h);
    CHECK_CTX(ClosedSilently(fd), h.substr(0, 40).c_str());
    close(fd);
  }
  // Stalled handshake: closed after the timeout, nothing written.
  int slow = Connect(t->port);
  WriteAll(slow, "GET ");
  CHECK(ClosedSilently(slow, 3));
  close(slow);
  // None of those consumed the real secret.
  int ok = Upgrade(t->port, t->path);
  CHECK(ok >= 0);
  CHECK(r.messages.empty() && r.closed.empty());
  // A protocol error (unmasked frame) closes it -> on_closed.
  WriteAll(ok, std::string("\x81\x01x", 3));
  CHECK(WaitFor([&] { return r.closed.size() == 1; }));
  close(ok);
  CHECK(b.GetStats().refused == heads.size() + 1);
}

void TestPendingCap() {
  Recorder r;
  pbh::InspectorBridge b(Record(&r), Fill);
  auto t = b.Open("t1#inspector");
  std::vector<int> idle;
  for (size_t i = 0; i < pbh::InspectorBridge::kMaxPending; i++) idle.push_back(Connect(t->port));
  CHECK(WaitFor([&] { return b.GetStats().pending == pbh::InspectorBridge::kMaxPending; }));
  // A new connection evicts the oldest handshake (closed without a byte), never itself.
  int extra = Connect(t->port);
  CHECK(ClosedSilently(idle[0]));
  CHECK(WaitFor([&] { return b.GetStats().pending == pbh::InspectorBridge::kMaxPending; }));
  // Squatters holding every slot do not lock the frontend out.
  int ok = Upgrade(t->port, t->path);
  CHECK(ok >= 0);
  CHECK(WaitFor([&] { return b.GetStats().connected == 1; }));
  close(ok);
  close(extra);
  for (int fd : idle) close(fd);
  CHECK(WaitFor([&] { return b.GetStats().pending == 0; }));
}

void TestCloseAndReopen() {
  Recorder r;
  pbh::InspectorBridge b(Record(&r), Fill);
  auto t1 = b.Open("a#inspector");
  auto t2 = b.Open("b#inspector");
  CHECK(t1 && t2 && t1->port == t2->port && t1->path != t2->path && t1->gen != t2->gen);
  int fa = Upgrade(t1->port, t1->path);
  CHECK(fa >= 0);
  CHECK(WaitFor([&] { return b.GetStats().connected == 1; }));
  // Close: the connection goes, no on_closed; the not-yet-used secret of b is unaffected.
  b.Close("a#inspector");
  bool eof = false;
  CHECK(ReadSome(fa, 1, 2, &eof).empty() && eof);
  close(fa);
  Pump(0.1);
  CHECK(r.closed.empty());
  // Revoked before use: refused.
  b.Close("b#inspector");
  int fb = Connect(t2->port);
  WriteAll(fb, Head(t2->path));
  CHECK(ClosedSilently(fb));
  close(fb);
  // Reopen: a new secret and generation; the old path stays refused.
  auto t3 = b.Open("a#inspector");
  CHECK(t3 && t3->path != t1->path && t3->gen > t2->gen);
  int old = Connect(t3->port);
  WriteAll(old, Head(t1->path));
  CHECK(ClosedSilently(old));
  close(old);
  int fresh = Upgrade(t3->port, t3->path);
  CHECK(fresh >= 0);
  // Opening the same surface again drops its connection silently (new secret, new generation).
  auto t4 = b.Open("a#inspector");
  CHECK(t4 && t4->gen > t3->gen);
  ReadSome(fresh, 1, 2, &eof);
  CHECK(eof);
  close(fresh);
  Pump(0.1);
  CHECK(r.closed.empty());
  // EOF from the frontend -> on_closed.
  int f5 = Upgrade(t4->port, t4->path);
  CHECK(f5 >= 0);
  CHECK(WaitFor([&] { return b.GetStats().connected == 1; }));
  close(f5);
  CHECK(WaitFor([&] { return r.closed.size() == 1; }));
  CHECK(r.closed.size() == 1 && r.closed[0].gen == t4->gen);
  // CloseAll stops the listener; nothing connects; Open restarts it.
  b.CloseAll();
  CHECK(!b.GetStats().listening);
  CHECK(Connect(t4->port) < 0);
  auto t6 = b.Open("a#inspector");
  CHECK(t6 && b.GetStats().listening);
}

}  // namespace

int main() {
  @autoreleasepool {
    TestHandshakeAndFrames();
    TestRefusals();
    TestPendingCap();
    TestCloseAndReopen();
  }
  return pbh_test::TestExit("inspector_bridge");
}
