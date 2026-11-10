// See inspector_bridge.h.
#import <Foundation/Foundation.h>

#include "inspector_bridge.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <unistd.h>

#include <map>
#include <vector>

#include "inspector_secret.h"
#include "log.h"
#include "ws_codec.h"

namespace pbh {

namespace {

// The fd is closed once every dispatch source on it was cancelled (closing it earlier races the sources).
struct FdCloser {
  int fd;
  int refs = 0;
};

void Attach(const std::shared_ptr<FdCloser>& closer, dispatch_source_t src) {
  closer->refs++;
  std::shared_ptr<FdCloser> keep = closer;
  dispatch_source_set_cancel_handler(src, ^{
    if (--keep->refs == 0) close(keep->fd);
  });
}

void Prepare(int fd) {
  fcntl(fd, F_SETFD, FD_CLOEXEC);
  fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
  int on = 1;
  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
}

}  // namespace

struct InspectorBridge::State : std::enable_shared_from_this<InspectorBridge::State> {
  struct Conn {
    uint64_t id = 0;
    int fd = -1;
    std::shared_ptr<FdCloser> closer;
    dispatch_source_t read_src = nil;
    dispatch_source_t write_src = nil;
    bool established = false;
    std::string surface;
    uint64_t gen = 0;
    std::string head;  // until established
    WsDecoder decoder;
    std::string out;
    size_t out_off = 0;
  };

  Callbacks callbacks;
  RandomFn random;
  double handshake_timeout;
  dispatch_queue_t queue = dispatch_queue_create("percolator.inspector-bridge", DISPATCH_QUEUE_SERIAL);
  int listen_fd = -1;
  int port = 0;
  dispatch_source_t accept_src = nil;
  InspectorSecrets secrets;
  std::map<std::string, uint64_t> gens;  // surface -> its current Open generation
  uint64_t next_gen = 0;
  uint64_t next_conn = 0;
  std::map<uint64_t, std::unique_ptr<Conn>> conns;
  uint64_t accepted = 0, refused = 0;

  bool Listen() {
    if (listen_fd >= 0) return true;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return false;
    Prepare(fd);
    sockaddr_in a{};
    a.sin_family = AF_INET;
    a.sin_len = sizeof a;
    a.sin_port = 0;
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    socklen_t len = sizeof a;
    if (bind(fd, reinterpret_cast<sockaddr*>(&a), sizeof a) != 0 || listen(fd, 16) != 0 ||
        getsockname(fd, reinterpret_cast<sockaddr*>(&a), &len) != 0) {
      Log("inspector bridge: listen failed: %s", strerror(errno));
      close(fd);
      return false;
    }
    listen_fd = fd;
    port = ntohs(a.sin_port);
    accept_src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, static_cast<uintptr_t>(fd), 0, queue);
    Attach(std::make_shared<FdCloser>(FdCloser{fd}), accept_src);
    std::weak_ptr<State> weak = shared_from_this();
    dispatch_source_set_event_handler(accept_src, ^{
      if (auto s = weak.lock()) s->Accept();
    });
    dispatch_resume(accept_src);
    Log("inspector bridge: listening on 127.0.0.1:%d (loopback only)", port);
    return true;
  }

  size_t Pending() const {
    size_t n = 0;
    for (auto& [id, c] : conns) n += c->established ? 0 : 1;
    return n;
  }
  size_t Connected() const { return conns.size() - Pending(); }

  void Accept() {
    for (;;) {
      int fd = accept(listen_fd, nullptr, nullptr);
      if (fd < 0) return;  // EAGAIN, or out of descriptors (the source fires again)
      Prepare(fd);
      // Full: the oldest handshake goes, never the newest (a local process holding every slot must not lock the
      // frontend out; the frontend sends its head at once, so it is never the oldest for long).
      if (Pending() >= kMaxPending) {
        for (auto& [id, old] : conns) {
          if (old->established) continue;
          Refuse(id);
          break;
        }
      }
      auto c = std::make_unique<Conn>();
      c->id = ++next_conn;
      c->fd = fd;
      c->closer = std::make_shared<FdCloser>(FdCloser{fd});
      c->read_src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, static_cast<uintptr_t>(fd), 0, queue);
      Attach(c->closer, c->read_src);
      uint64_t cid = c->id;
      std::weak_ptr<State> weak = shared_from_this();
      dispatch_source_set_event_handler(c->read_src, ^{
        if (auto s = weak.lock()) s->Read(cid);
      });
      dispatch_resume(c->read_src);
      conns[cid] = std::move(c);
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(handshake_timeout * NSEC_PER_SEC)), queue, ^{
        auto s = weak.lock();
        if (!s) return;
        auto it = s->conns.find(cid);
        if (it != s->conns.end() && !it->second->established) s->Refuse(cid);
      });
    }
  }

  Conn* Find(uint64_t cid) {
    auto it = conns.find(cid);
    return it == conns.end() ? nullptr : it->second.get();
  }

  Conn* ForSurface(const std::string& surface) {
    for (auto& [id, c] : conns) {
      if (c->established && c->surface == surface) return c.get();
    }
    return nullptr;
  }

  void Drop(uint64_t cid, bool notify, const char* why) {
    auto it = conns.find(cid);
    if (it == conns.end()) return;
    std::unique_ptr<Conn> c = std::move(it->second);
    conns.erase(it);
    if (c->read_src) dispatch_source_cancel(c->read_src);
    if (c->write_src) dispatch_source_cancel(c->write_src);
    if (!c->established || !notify) return;
    Log("inspector bridge: frontend of %s gone (%s)", c->surface.c_str(), why);
    auto cb = callbacks.on_closed;
    std::string surface = c->surface;
    uint64_t gen = c->gen;
    if (cb) dispatch_async(dispatch_get_main_queue(), ^{ cb(surface, gen, why); });
  }

  // Never a byte to a connection that did not present a live secret.
  void Refuse(uint64_t cid) {
    refused++;
    Drop(cid, false, "refused");
  }

  void Read(uint64_t cid) {
    Conn* c = Find(cid);
    if (!c) return;
    char buf[65536];
    for (;;) {
      ssize_t n = read(c->fd, buf, sizeof buf);
      if (n < 0 && errno == EINTR) continue;
      if (n < 0 && errno == EAGAIN) return;
      if (n <= 0) {
        if (c->established) Drop(cid, true, "closed");
        else Refuse(cid);
        return;
      }
      std::string_view chunk(buf, static_cast<size_t>(n));
      if (!c->established) {
        c->head.append(chunk);
        size_t end = WsHeadEnd(c->head);
        if (end == std::string::npos) {
          if (c->head.size() > kMaxWsHead) return Refuse(cid);
          continue;
        }
        std::optional<WsHandshake> h = ParseWsHandshake(std::string_view(c->head).substr(0, end));
        std::optional<std::string> surface = h ? secrets.Claim(h->path) : std::nullopt;
        if (!surface) return Refuse(cid);
        auto g = gens.find(*surface);
        c->established = true;
        c->surface = *surface;
        c->gen = g == gens.end() ? 0 : g->second;
        accepted++;
        std::string rest = c->head.substr(end);
        c->head.clear();
        Log("inspector bridge: frontend of %s attached", c->surface.c_str());
        Enqueue(c, WsAcceptResponse(h->key));
        if (!Find(cid)) return;
        if (!rest.empty() && !Decode(cid, rest)) return;
        continue;
      }
      if (!Decode(cid, chunk)) return;
    }
  }

  // false: the connection was dropped.
  bool Decode(uint64_t cid, std::string_view bytes) {
    Conn* c = Find(cid);
    if (!c) return false;
    std::vector<WsDecoder::Message> msgs;
    if (!c->decoder.Feed(bytes, &msgs)) {
      Drop(cid, true, "protocol error");
      return false;
    }
    for (WsDecoder::Message& m : msgs) {
      switch (m.op) {
        case WsOpcode::Text: {
          auto cb = callbacks.on_message;
          std::string surface = c->surface;
          uint64_t gen = c->gen;
          auto text = std::make_shared<std::string>(std::move(m.payload));
          if (cb) dispatch_async(dispatch_get_main_queue(), ^{ cb(surface, gen, std::move(*text)); });
          break;
        }
        case WsOpcode::Ping:
          Enqueue(c, WsFrame(WsOpcode::Pong, m.payload));
          if (!Find(cid)) return false;
          break;
        case WsOpcode::Close:
          // Best effort echo, then gone.
          Enqueue(c, WsFrame(WsOpcode::Close, ""));
          Drop(cid, true, "closed");
          return false;
        default:
          break;
      }
    }
    return true;
  }

  void Enqueue(Conn* c, std::string bytes) {
    if (c->out.size() - c->out_off + bytes.size() > kMaxBacklog) {
      Drop(c->id, true, "backlog");
      return;
    }
    c->out += bytes;
    Flush(c->id);
  }

  void Flush(uint64_t cid) {
    Conn* c = Find(cid);
    if (!c) return;
    while (c->out_off < c->out.size()) {
      ssize_t w = write(c->fd, c->out.data() + c->out_off, c->out.size() - c->out_off);
      if (w < 0 && errno == EINTR) continue;
      if (w < 0 && errno == EAGAIN) break;
      if (w <= 0) {
        Drop(cid, true, "write failed");
        return;
      }
      c->out_off += static_cast<size_t>(w);
    }
    if (c->out_off == c->out.size()) {
      c->out.clear();
      c->out_off = 0;
    } else if (c->out_off > (size_t{1} << 20)) {
      c->out.erase(0, c->out_off);
      c->out_off = 0;
    }
    bool unsent = c->out_off < c->out.size();
    if (unsent && !c->write_src) {
      c->write_src = dispatch_source_create(DISPATCH_SOURCE_TYPE_WRITE, static_cast<uintptr_t>(c->fd), 0, queue);
      Attach(c->closer, c->write_src);
      std::weak_ptr<State> weak = shared_from_this();
      dispatch_source_set_event_handler(c->write_src, ^{
        if (auto s = weak.lock()) s->Flush(cid);
      });
      dispatch_resume(c->write_src);
    } else if (!unsent && c->write_src) {
      dispatch_source_cancel(c->write_src);
      c->write_src = nil;
    }
  }

  void DropSurface(const std::string& surface) {
    for (Conn* c = ForSurface(surface); c; c = ForSurface(surface)) Drop(c->id, false, "closed by the host");
  }

  void CloseAll() {
    std::vector<uint64_t> ids;
    for (auto& [id, c] : conns) ids.push_back(id);
    for (uint64_t id : ids) Drop(id, false, "closed by the host");
    secrets = InspectorSecrets();
    gens.clear();
    if (accept_src) dispatch_source_cancel(accept_src);
    accept_src = nil;
    listen_fd = -1;  // closed by the source's cancel handler
    port = 0;
  }
};

InspectorBridge::InspectorBridge(Callbacks callbacks, RandomFn random, double handshake_timeout)
    : state_(std::make_shared<State>()) {
  state_->callbacks = std::move(callbacks);
  state_->random = random ? std::move(random) : RandomFn([](uint8_t* b, size_t n) { arc4random_buf(b, n); });
  state_->handshake_timeout = handshake_timeout;
}

InspectorBridge::~InspectorBridge() { CloseAll(); }

std::optional<InspectorBridge::Ticket> InspectorBridge::Open(const std::string& surface) {
  __block std::optional<Ticket> ticket;
  std::shared_ptr<State> s = state_;
  dispatch_sync(s->queue, ^{
    if (!s->Listen()) return;
    s->DropSurface(surface);
    uint8_t bytes[kInspectorSecretBytes];
    s->random(bytes, sizeof bytes);
    Ticket t;
    t.port = s->port;
    t.path = s->secrets.Add(surface, bytes);
    t.gen = ++s->next_gen;
    s->gens[surface] = t.gen;
    ticket = t;
  });
  return ticket;
}

void InspectorBridge::Close(const std::string& surface) {
  std::shared_ptr<State> s = state_;
  dispatch_sync(s->queue, ^{
    s->secrets.Remove(surface);
    s->gens.erase(surface);
    s->DropSurface(surface);
  });
}

void InspectorBridge::Send(const std::string& surface, std::string message) {
  std::shared_ptr<State> s = state_;
  auto text = std::make_shared<std::string>(std::move(message));
  std::string target = surface;  // a block captures a reference parameter by reference: copy it
  dispatch_async(s->queue, ^{
    if (State::Conn* c = s->ForSurface(target)) s->Enqueue(c, WsFrame(WsOpcode::Text, *text));
  });
}

void InspectorBridge::CloseAll() {
  std::shared_ptr<State> s = state_;
  dispatch_sync(s->queue, ^{ s->CloseAll(); });
}

InspectorBridge::Stats InspectorBridge::GetStats() {
  __block Stats st;
  std::shared_ptr<State> s = state_;
  dispatch_sync(s->queue, ^{
    st.listening = s->listen_fd >= 0;
    st.pending = s->Pending();
    st.connected = s->Connected();
    st.accepted = s->accepted;
    st.refused = s->refused;
  });
  return st;
}

}  // namespace pbh
