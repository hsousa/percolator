#include "socket_server.h"

#include "args.h"

#import <Foundation/Foundation.h>

#include <errno.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/ucred.h>
#include <sys/un.h>
#include <unistd.h>

#include <cstring>
#include <deque>
#include <map>
#include <memory>
#include <mutex>
#include <vector>

#include "log.h"
#include "media_channel.h"

namespace pbh {

namespace {

// Closes a descriptor once every dispatch source on it was cancelled (closing under a live source is undefined).
// Touched only on the server queue (cancel handlers run there).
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

std::string Errno(const char* what) { return std::string(what) + ": " + strerror(errno); }

bool PeerIsOurUser(int fd) {
  xucred cred{};
  socklen_t len = sizeof cred;
  return getsockopt(fd, SOL_LOCAL, LOCAL_PEERCRED, &cred, &len) == 0 && cred.cr_version == XUCRED_VERSION &&
         cred.cr_uid == geteuid();
}

void SetCloexecNoSigpipe(int fd) {
  fcntl(fd, F_SETFD, FD_CLOEXEC);
  int on = 1;
  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
}

// A short handshake reply on a fresh non-blocking socket (its send buffer is empty). false = not all written.
bool WriteSmall(int fd, const std::string& s) {
  size_t off = 0;
  while (off < s.size()) {
    ssize_t w = write(fd, s.data() + off, s.size() - off);
    if (w < 0 && errno == EINTR) continue;
    if (w <= 0) return false;
    off += static_cast<size_t>(w);
  }
  return true;
}

}  // namespace

struct SocketServer::State : std::enable_shared_from_this<SocketServer::State> {
  State(std::string t, PeerVerifier* v, double timeout, const SocketLimits& l)
      : token(std::move(t)), verifier(v), pre_auth_timeout(timeout), limits(l), budget(l.output) {}

  // An accepted connection that has not authenticated yet (server queue only).
  struct Pending {
    int fd = -1;
    std::shared_ptr<FdCloser> closer;
    dispatch_source_t read_src;
    std::string inbuf;
    bool authed = false;  // the media candidate after its auth line, waiting for `media`
  };
  struct MediaOut {
    std::string sid;
    std::string bytes;
    bool ended = false;  // kMediaEnded: the sid's last record; its accounting goes once written
    bool still = false;  // kMediaStill: accounted apart (MediaBacklog::OfferStill)
  };

  const std::string token;
  PeerVerifier* const verifier;
  const double pre_auth_timeout;
  std::function<bool(int)> same_user;  // test seam; empty = LOCAL_PEERCRED
  std::map<uint64_t, Pending> pending;
  uint64_t next_serial = 1;
  uint64_t owner_serial = 0;
  uint64_t auth_failures = 0;
  bool gave_up = false;  // kMaxAuthFailures reached: every connection refused
  SocketLimits limits;
  OutputBudget budget;
  dispatch_queue_t queue;
  Callbacks callbacks;
  std::string path;
  dev_t dev = 0;
  ino_t ino = 0;
  bool bound = false;
  bool closed = false;
  int listen_fd = -1;
  dispatch_source_t accept_src;
  bool accept_suspended = false;
  uint64_t accept_errors = 0;
  // Owner (server queue only).
  int owner_fd = -1;
  bool had_owner = false;
  bool lost_reported = false;
  std::shared_ptr<FdCloser> owner_closer;
  dispatch_source_t read_src;
  dispatch_source_t write_src;
  std::string inbuf;
  size_t scanned = 0;  // inbuf bytes already searched for '\n'
  std::string outbuf;
  size_t out_off = 0;
  // Media connection (#317; server queue only).
  uint64_t media_candidate = 0;  // serial of the one connection pending while owned, 0 = none
  int media_fd = -1;
  uint64_t media_serial = 0;
  std::shared_ptr<FdCloser> media_closer;
  dispatch_source_t media_read_src;
  dispatch_source_t media_write_src;
  std::string media_inbuf;
  size_t media_scanned = 0;
  // Shared with SendMedia/ForgetMediaSid callers (any thread): guarded by media_mu, never held across a write. The
  // front record may be on the wire: only the server queue pops it (ForgetMediaSid keeps it).
  std::mutex media_mu;
  bool media_open = false;
  uint64_t media_gen = 0;  // media_serial of the connection media_out belongs to
  std::deque<std::shared_ptr<MediaOut>> media_out;
  size_t media_off = 0;  // bytes of media_out.front() already written
  MediaBacklog media_backlog;
  uint64_t media_dropped = 0;

  size_t Queued() const { return outbuf.size() - out_off; }
  void Accept();
  void BackOffAccept();
  void ReadConn(uint64_t serial);
  void ReadPending(uint64_t serial);
  void ClosePending(uint64_t serial);
  void ClosePendingAll();
  void AuthFailed(const char* why);
  void Promote(uint64_t serial, int64_t id, size_t line_end);
  void Read();
  void ProcessLines();
  void Flush();
  void Enqueue(const std::string& line, bool event);
  void DropOwner(const char* why, bool report);
  void PromoteMedia(uint64_t serial, int64_t id, size_t line_end);
  void ReadMedia();
  void ProcessMediaLines();
  void FlushMedia();
  void DropMedia(const char* why, bool report);
  void ResetMediaQueue(bool open, uint64_t gen);
};

SocketServer::SocketServer(std::string token, PeerVerifier* verifier, double pre_auth_timeout,
                           const SocketLimits& limits)
    : state_(std::make_shared<State>(std::move(token), verifier, pre_auth_timeout, limits)) {
  state_->queue = dispatch_queue_create("dev.percolator.browser-host.socket", DISPATCH_QUEUE_SERIAL);
}

SocketServer::~SocketServer() { Close(); }

bool SocketServer::Bind(const std::string& path, std::string* error) {
  State* s = state_.get();
  if (!SocketDirIsOurs(path, error)) return false;
  struct stat st{};
  sockaddr_un addr{};
  addr.sun_family = AF_UNIX;
  if (path.size() >= sizeof addr.sun_path) {
    *error = "socket path too long: " + path;
    return false;
  }
  memcpy(addr.sun_path, path.c_str(), path.size() + 1);
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd < 0) {
    *error = Errno("socket");
    return false;
  }
  fcntl(fd, F_SETFD, FD_CLOEXEC);
  // Created 0600: no window where another user could connect before the chmod. Main thread, before CEF starts any
  // thread that could create files under the narrowed umask.
  mode_t old = umask(0177);
  int rc = bind(fd, reinterpret_cast<sockaddr*>(&addr), sizeof addr);
  int bind_errno = errno;
  umask(old);
  if (rc != 0) {
    errno = bind_errno;
    *error = Errno(("bind " + path).c_str());
    close(fd);
    return false;
  }
  if (chmod(path.c_str(), 0600) != 0 || lstat(path.c_str(), &st) != 0 || !S_ISSOCK(st.st_mode)) {
    *error = Errno(("chmod " + path).c_str());
    unlink(path.c_str());
    close(fd);
    return false;
  }
  s->dev = st.st_dev;
  s->ino = st.st_ino;
  s->bound = true;
  s->path = path;
  // Room for every pending connection plus the daemon's: squatters filling the backlog must not refuse it.
  if (listen(fd, static_cast<int>(kMaxPending) + 1) != 0) {
    *error = Errno("listen");
    Close();
    close(fd);
    return false;
  }
  fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
  s->listen_fd = fd;
  return true;
}

void SocketServer::Start(Callbacks callbacks) {
  State* s = state_.get();
  dispatch_sync(s->queue, ^{
    if (s->closed || s->listen_fd < 0) return;
    s->callbacks = callbacks;
    s->accept_src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, static_cast<uintptr_t>(s->listen_fd), 0, s->queue);
    auto closer = std::make_shared<FdCloser>(FdCloser{s->listen_fd});
    Attach(closer, s->accept_src);
    dispatch_source_set_event_handler(s->accept_src, ^{ s->Accept(); });
    dispatch_resume(s->accept_src);
  });
}

void SocketServer::SetSameUserCheckForTesting(std::function<bool(int fd)> check) {
  State* s = state_.get();
  dispatch_sync(s->queue, ^{
    s->same_user = check;
  });
}

// Out of descriptors: the connection stays in the backlog and the read source would fire again at once. Pause it.
void SocketServer::State::BackOffAccept() {
  accept_errors++;
  if (accept_suspended || !accept_src) return;
  if (accept_errors == 1 || accept_errors % 100 == 0) {
    Log("socket: accept failed (%s), retrying in %lld ms (%llu failures)", strerror(errno),
        static_cast<long long>(kAcceptBackoffMs), static_cast<unsigned long long>(accept_errors));
  }
  accept_suspended = true;
  dispatch_suspend(accept_src);
  std::weak_ptr<State> weak = weak_from_this();
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kAcceptBackoffMs * static_cast<int64_t>(NSEC_PER_MSEC)), queue, ^{
    std::shared_ptr<State> me = weak.lock();
    if (!me || !me->accept_suspended || !me->accept_src) return;
    me->accept_suspended = false;
    dispatch_resume(me->accept_src);
    // Retry now: the source may not fire again for a connection already pending. (macOS 27 measured: the failed
    // accept already dropped that connection, so this finds the backlog empty; the backoff still bounds a spin.)
    me->Accept();
  });
}

void SocketServer::State::Accept() {
  for (;;) {
    int c = accept(listen_fd, nullptr, nullptr);
    if (c < 0) {
      if (errno == EINTR || errno == ECONNABORTED) continue;
      if (errno == EMFILE || errno == ENFILE || errno == ENOBUFS || errno == ENOMEM) BackOffAccept();
      return;  // EAGAIN: drained
    }
    SetCloexecNoSigpipe(c);
    bool owned = owner_fd >= 0;
    // While owned: one candidate for the media connection, any other refused (not counted).
    if (closed || gave_up || (had_owner && !owned) || (owned && media_candidate != 0)) {
      Log("socket: refused a connection (%s)", gave_up            ? "too many failed authentications"
                                               : closed           ? "closing"
                                               : !owned           ? "owner already left"
                                                                  : "owner attached, a media candidate pending");
      close(c);
      continue;
    }
    if (pending.size() >= kMaxPending) {
      Log("socket: refused a connection (%zu unauthenticated connections pending)", pending.size());
      close(c);
      continue;
    }
    if (!(same_user ? same_user(c) : PeerIsOurUser(c))) {
      close(c);
      AuthFailed("peer is not our user");
      continue;
    }
    if (verifier && !verifier->Accept(c)) {
      // Best effort (fresh socket, empty send buffer): the daemon reads it as its own signature being refused.
      fcntl(c, F_SETFL, fcntl(c, F_GETFL) | O_NONBLOCK);
      WriteSmall(c, kPeerRefusedLine);
      close(c);
      AuthFailed("peer code signature rejected");
      continue;
    }
    fcntl(c, F_SETFL, fcntl(c, F_GETFL) | O_NONBLOCK);
    uint64_t serial = next_serial++;
    if (owned) media_candidate = serial;
    Pending& p = pending[serial];
    p.fd = c;
    p.closer = std::make_shared<FdCloser>(FdCloser{c});
    p.read_src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, static_cast<uintptr_t>(c), 0, queue);
    Attach(p.closer, p.read_src);
    State* me = this;
    // One handler for the connection's life: it is a pending one until Promote makes it the owner.
    dispatch_source_set_event_handler(p.read_src, ^{ me->ReadConn(serial); });
    dispatch_resume(p.read_src);
    std::weak_ptr<State> weak = weak_from_this();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(pre_auth_timeout * NSEC_PER_SEC)), queue, ^{
      std::shared_ptr<State> strong = weak.lock();
      if (!strong || !strong->pending.count(serial)) return;
      strong->ClosePending(serial);
      strong->AuthFailed("no auth in time");
    });
  }
}

void SocketServer::State::ReadConn(uint64_t serial) {
  if (serial == owner_serial) {
    Read();
  } else if (media_fd >= 0 && serial == media_serial) {
    ReadMedia();
  } else {
    ReadPending(serial);
  }
}

void SocketServer::State::ClosePending(uint64_t serial) {
  auto it = pending.find(serial);
  if (it == pending.end()) return;
  shutdown(it->second.fd, SHUT_RDWR);  // the peer sees EOF at once; the fd closes in the cancel handler
  dispatch_source_cancel(it->second.read_src);
  pending.erase(it);
  if (serial == media_candidate) media_candidate = 0;
}

void SocketServer::State::ClosePendingAll() {
  std::vector<uint64_t> serials;
  for (const auto& [serial, p] : pending) serials.push_back(serial);
  for (uint64_t serial : serials) ClosePending(serial);
}

// Silent: nothing is ever answered before authentication (no information for the peer). The token is never logged.
void SocketServer::State::AuthFailed(const char* why) {
  auth_failures++;
  Log("socket: authentication failed (%s; %llu so far)", why, static_cast<unsigned long long>(auth_failures));
  // Exhaustion applies only while unowned: an owned host never quits because of a probe (counted and logged above).
  if (owner_fd >= 0 || gave_up || auth_failures < static_cast<uint64_t>(kMaxAuthFailures)) return;
  gave_up = true;
  ClosePendingAll();
  std::function<void()> cb = callbacks.on_auth_exhausted;
  if (cb) dispatch_async(dispatch_get_main_queue(), ^{ cb(); });
}

void SocketServer::State::ReadPending(uint64_t serial) {
  auto it = pending.find(serial);
  if (it == pending.end()) return;
  Pending& p = it->second;
  char buf[4096];
  ssize_t n = read(p.fd, buf, sizeof buf);
  if (n < 0 && (errno == EAGAIN || errno == EINTR)) return;
  if (n <= 0) {
    // Connect + close with no byte = the launcher's liveness probe: not a failure.
    bool probe = p.inbuf.empty() && !p.authed;
    bool authed = p.authed;
    ClosePending(serial);
    if (!probe) AuthFailed(authed ? "closed before the media handshake" : "closed before authenticating");
    return;
  }
  p.inbuf.append(buf, static_cast<size_t>(n));
  for (;;) {
    size_t nl = p.inbuf.find('\n');
    if (nl == std::string::npos ? p.inbuf.size() > kMaxPreAuthLine : nl > kMaxPreAuthLine) {
      ClosePending(serial);
      AuthFailed("pre-auth line over the limit");
      return;
    }
    if (nl == std::string::npos) return;
    std::string line = p.inbuf.substr(0, nl + 1);
    Request req;
    if (p.authed) {
      // The media candidate's second line: exactly `media`, no args.
      if (!ParseRequest(line, &req) || req.op != "media" || !req.args.empty()) {
        ClosePending(serial);
        AuthFailed("authenticated second connection did not open the media channel");
        return;
      }
      PromoteMedia(serial, req.id, nl + 1);
      return;
    }
    std::optional<std::string> got = ParseAuth(line);
    if (!got || got->size() != token.size() || token.empty() ||
        timingsafe_bcmp(got->data(), token.data(), token.size()) != 0 || !ParseRequest(line, &req)) {
      ClosePending(serial);
      AuthFailed("first line is not a valid auth");
      return;
    }
    if (owner_fd < 0) {
      Promote(serial, req.id, nl + 1);
      return;
    }
    // Owned: this is the media candidate (Accept admits no other). Authenticated; `media` must follow.
    if (!WriteSmall(p.fd, FormatReply(req.id, true, "", "", {}) + "\n")) {
      ClosePending(serial);
      return;
    }
    p.authed = true;
    p.inbuf.erase(0, nl + 1);
  }
}

// First valid auth: the owner for life. Reply first, then on_owner_connected, then whatever followed the auth line.
void SocketServer::State::Promote(uint64_t serial, int64_t id, size_t line_end) {
  auto it = pending.find(serial);
  Pending p = std::move(it->second);
  pending.erase(it);
  ClosePendingAll();
  owner_fd = p.fd;
  owner_serial = serial;
  had_owner = true;
  owner_closer = p.closer;
  read_src = p.read_src;
  inbuf = p.inbuf.substr(line_end);
  scanned = 0;
  Log("socket: owner authenticated");
  Enqueue(FormatReply(id, true, "", "", {}), false);
  if (owner_fd < 0) return;
  std::function<void()> cb = callbacks.on_owner_connected;
  if (cb) dispatch_async(dispatch_get_main_queue(), ^{ cb(); });
  ProcessLines();
}

void SocketServer::State::Read() {
  if (owner_fd < 0) return;
  char buf[1 << 16];
  ssize_t n = read(owner_fd, buf, sizeof buf);
  if (n < 0 && (errno == EAGAIN || errno == EINTR)) return;
  if (n <= 0) {
    DropOwner(n == 0 ? "owner closed the socket" : "socket read failed", true);
    return;
  }
  inbuf.append(buf, static_cast<size_t>(n));
  ProcessLines();
}

void SocketServer::State::ProcessLines() {
  size_t start = 0;
  for (size_t i = scanned; i < inbuf.size(); i++) {
    if (inbuf[i] != '\n') continue;
    if (i - start > limits.max_line) {
      DropOwner("request line over the limit", true);
      return;
    }
    auto req = std::make_shared<Request>();
    std::string line = inbuf.substr(start, i - start + 1);
    bool parsed = ParseRequest(line, req.get());
    if (parsed && req->op == "auth") {  // no re-auth
      Log("socket: auth on an authenticated connection refused");
      Enqueue(FormatReply(req->id, false, "invalidRequest", "already authenticated", {}), false);
      if (owner_fd < 0) return;
    } else if (parsed && req->op == "media") {  // the media channel is its own connection
      Log("socket: media on the owner connection refused");
      Enqueue(FormatReply(req->id, false, "invalidRequest", "media is a second connection", {}), false);
      if (owner_fd < 0) return;
    } else if (parsed) {
      std::function<void(const Request&)> cb = callbacks.on_request;
      if (cb) dispatch_async(dispatch_get_main_queue(), ^{ cb(*req); });
    } else if (int64_t id = 0; PeekRequestId(line, &id)) {
      Log("socket: malformed request %lld (%zu bytes) refused", static_cast<long long>(id), i - start);
      Enqueue(FormatReply(id, false, "invalidRequest", "malformed request", {}), false);
      if (owner_fd < 0) return;
    } else {
      Log("socket: malformed request line (%zu bytes) dropped", i - start);
    }
    start = i + 1;
  }
  inbuf.erase(0, start);
  scanned = inbuf.size();
  if (inbuf.size() > limits.max_line) DropOwner("request line over the limit", true);
}

void SocketServer::State::Flush() {
  for (;;) {
    while (owner_fd >= 0 && out_off < outbuf.size()) {
      ssize_t w = write(owner_fd, outbuf.data() + out_off, outbuf.size() - out_off);
      if (w < 0 && errno == EINTR) continue;
      if (w < 0 && errno == EAGAIN) break;
      if (w <= 0) {
        DropOwner("socket write failed", true);
        return;
      }
      out_off += static_cast<size_t>(w);
    }
    if (owner_fd < 0) return;
    // Backlog drained enough after shedding: tell the owner how many events it missed (never shed itself).
    uint64_t shed = budget.Drained(Queued());
    if (!shed) break;
    Log("socket: %llu events shed (owner not reading)", static_cast<unsigned long long>(shed));
    outbuf += FormatEvent("events.dropped", "", {{"count", std::to_string(shed)}, {"reason", "backlog"}});
    outbuf += '\n';
  }
  if (out_off == outbuf.size()) {
    outbuf.clear();
    out_off = 0;
  } else if (out_off > (size_t{1} << 20)) {
    outbuf.erase(0, out_off);
    out_off = 0;
  }
  bool unsent = out_off < outbuf.size();
  if (unsent && !write_src) {
    write_src = dispatch_source_create(DISPATCH_SOURCE_TYPE_WRITE, static_cast<uintptr_t>(owner_fd), 0, queue);
    Attach(owner_closer, write_src);
    State* me = this;
    dispatch_source_set_event_handler(write_src, ^{ me->Flush(); });
    dispatch_resume(write_src);
  } else if (!unsent && write_src) {
    dispatch_source_cancel(write_src);
    write_src = nil;
  }
}

void SocketServer::State::Enqueue(const std::string& line, bool event) {
  if (owner_fd < 0) return;
  switch (budget.Admit(Queued(), line.size() + 1, event)) {
    case OutputBudget::Action::Shed:
      return;
    case OutputBudget::Action::Overflow:
      DropOwner("owner not reading (replies over the limit)", true);
      return;
    case OutputBudget::Action::Queue:
      break;
  }
  outbuf += line;
  outbuf += '\n';
  Flush();
}

void SocketServer::State::DropOwner(const char* why, bool report) {
  if (owner_fd < 0) return;
  Log("socket: owner dropped (%s)", why);
  // Wake a peer blocked on us at once; the fd itself closes in the last cancel handler.
  shutdown(owner_fd, SHUT_RDWR);
  if (read_src) dispatch_source_cancel(read_src);
  if (write_src) dispatch_source_cancel(write_src);
  read_src = nil;
  write_src = nil;
  owner_closer.reset();
  owner_fd = -1;
  inbuf.clear();
  scanned = 0;
  outbuf.clear();
  out_off = 0;
  if (media_candidate) ClosePending(media_candidate);
  DropMedia("owner lost", report);
  if (!report || lost_reported) return;
  lost_reported = true;
  std::function<void(const char*)> cb = callbacks.on_owner_lost;
  std::string reason = why;
  if (cb) dispatch_async(dispatch_get_main_queue(), ^{ cb(reason.c_str()); });
}

void SocketServer::State::ResetMediaQueue(bool open, uint64_t gen) {
  std::lock_guard<std::mutex> lock(media_mu);
  media_open = open;
  media_gen = gen;
  media_out.clear();
  media_off = 0;
  media_backlog = MediaBacklog();
}

// `media` after a valid auth: answered, then the media connection (a live one is replaced), then pipelined lines.
void SocketServer::State::PromoteMedia(uint64_t serial, int64_t id, size_t line_end) {
  auto it = pending.find(serial);
  Pending p = std::move(it->second);
  pending.erase(it);
  if (serial == media_candidate) media_candidate = 0;
  if (!WriteSmall(p.fd, FormatReply(id, true, "", "", {{"media", "ready"}}) + "\n")) {
    shutdown(p.fd, SHUT_RDWR);
    dispatch_source_cancel(p.read_src);
    return;
  }
  DropMedia("replaced", true);
  media_fd = p.fd;
  media_serial = serial;
  media_closer = p.closer;
  media_read_src = p.read_src;
  media_inbuf = p.inbuf.substr(line_end);
  media_scanned = 0;
  // Closed until the main queue gets here: the replaced connection's on_media_lost runs on main first (its sessions
  // go), so a frame an old session sends meanwhile (main queue) is NoChannel, never a record on this connection.
  ResetMediaQueue(false, serial);
  Log("socket: media connection ready");
  std::function<void()> cb = callbacks.on_media_ready;
  std::weak_ptr<State> weak = weak_from_this();
  dispatch_async(dispatch_get_main_queue(), ^{
    if (std::shared_ptr<State> st = weak.lock()) {
      std::lock_guard<std::mutex> lock(st->media_mu);
      if (st->media_gen == serial) st->media_open = true;  // still this connection (not dropped since)
    }
    if (cb) cb();
  });
  ProcessMediaLines();
}

void SocketServer::State::ReadMedia() {
  if (media_fd < 0) return;
  char buf[1 << 16];
  ssize_t n = read(media_fd, buf, sizeof buf);
  if (n < 0 && (errno == EAGAIN || errno == EINTR)) return;
  if (n <= 0) {
    DropMedia(n == 0 ? "media closed the socket" : "media read failed", true);
    return;
  }
  media_inbuf.append(buf, static_cast<size_t>(n));
  ProcessMediaLines();
}

// Control lines: parsed ones delivered, refused ones logged and dropped (never answered: the media direction
// host -> daemon carries binary records only).
void SocketServer::State::ProcessMediaLines() {
  size_t start = 0;
  for (size_t i = media_scanned; i < media_inbuf.size(); i++) {
    if (media_inbuf[i] != '\n') continue;
    if (i - start > kMaxMediaControlLine) {
      DropMedia("media control line over the limit", true);
      return;
    }
    auto req = std::make_shared<Request>();
    if (ParseRequest(media_inbuf.substr(start, i - start + 1), req.get())) {
      std::function<void(const Request&)> cb = callbacks.on_media_control;
      if (cb) dispatch_async(dispatch_get_main_queue(), ^{ cb(*req); });
    } else {
      Log("socket: malformed media control line (%zu bytes) dropped", i - start);
    }
    start = i + 1;
  }
  media_inbuf.erase(0, start);
  media_scanned = media_inbuf.size();
  if (media_inbuf.size() > kMaxMediaControlLine) DropMedia("media control line over the limit", true);
}

void SocketServer::State::FlushMedia() {
  bool unsent = false;
  bool failed = false;
  for (;;) {
    if (media_fd < 0) return;
    // The nonblocking write happens under media_mu: ForgetMediaSid decides from media_off whether the front record
    // has started on the wire, so a write must never be in flight outside the lock.
    std::lock_guard<std::mutex> lock(media_mu);
    if (!media_open || media_gen != media_serial || media_out.empty()) break;
    std::shared_ptr<MediaOut> rec = media_out.front();
    ssize_t w = write(media_fd, rec->bytes.data() + media_off, rec->bytes.size() - media_off);
    if (w < 0 && errno == EINTR) continue;
    if (w < 0 && errno == EAGAIN) {
      unsent = true;
      break;
    }
    if (w <= 0) {
      failed = true;
      break;
    }
    media_off += static_cast<size_t>(w);
    if (media_off == rec->bytes.size()) {
      media_out.pop_front();
      media_off = 0;
      if (rec->still) {
        media_backlog.StillSent(rec->sid, rec->bytes.size());
      } else {
        media_backlog.Sent(rec->sid, rec->bytes.size());
      }
      if (rec->ended) media_backlog.Forget(rec->sid);
    }
  }
  if (failed) {
    DropMedia("media write failed", true);
    return;
  }
  if (unsent && !media_write_src) {
    media_write_src = dispatch_source_create(DISPATCH_SOURCE_TYPE_WRITE, static_cast<uintptr_t>(media_fd), 0, queue);
    Attach(media_closer, media_write_src);
    State* me = this;
    dispatch_source_set_event_handler(media_write_src, ^{ me->FlushMedia(); });
    dispatch_resume(media_write_src);
  } else if (!unsent && media_write_src) {
    dispatch_source_cancel(media_write_src);
    media_write_src = nil;
  }
}

void SocketServer::State::DropMedia(const char* why, bool report) {
  if (media_fd < 0) return;
  Log("socket: media connection dropped (%s)", why);
  shutdown(media_fd, SHUT_RDWR);
  if (media_read_src) dispatch_source_cancel(media_read_src);
  if (media_write_src) dispatch_source_cancel(media_write_src);
  media_read_src = nil;
  media_write_src = nil;
  media_closer.reset();
  media_fd = -1;
  media_serial = 0;
  media_inbuf.clear();
  media_scanned = 0;
  ResetMediaQueue(false, 0);
  if (!report) return;
  std::function<void(const char*)> cb = callbacks.on_media_lost;
  std::string reason = why;
  if (cb) dispatch_async(dispatch_get_main_queue(), ^{ cb(reason.c_str()); });
}

SocketServer::MediaSend SocketServer::SendMedia(const std::string& sid, std::string record, bool keyframe) {
  std::shared_ptr<State> s = state_;
  uint64_t gen = 0;
  {
    std::lock_guard<std::mutex> lock(s->media_mu);
    if (!s->media_open) return MediaSend::NoChannel;
    // Flags byte: after u32 len and the sid (u8 length + bytes); EncodeMediaRecord's layout.
    size_t at = record.size() > 4 ? 5 + static_cast<uint8_t>(record[4]) : record.size();
    bool ended = at < record.size() && (static_cast<uint8_t>(record[at]) & kMediaEnded);
    bool still = at < record.size() && (static_cast<uint8_t>(record[at]) & kMediaStill);
    switch (still ? s->media_backlog.OfferStill(sid, record.size()) : s->media_backlog.Offer(sid, record.size(), keyframe, ended)) {
      case MediaBacklog::Verdict::Drop:
        s->media_dropped++;
        return MediaSend::Dropped;
      case MediaBacklog::Verdict::Lost:
        s->media_dropped++;
        return MediaSend::Lost;
      case MediaBacklog::Verdict::Queue:
        break;
    }
    if (!s->media_backlog.OverConnectionLimit()) {
      s->media_out.push_back(std::make_shared<State::MediaOut>(State::MediaOut{sid, std::move(record), ended, still}));
    } else {
      // The daemon stopped reading media altogether: close the queue now (later sends = NoChannel), drop the
      // connection on the server queue.
      gen = s->media_gen;
      s->media_open = false;
      s->media_out.clear();
      s->media_off = 0;
      s->media_backlog = MediaBacklog();
      s->media_dropped++;
    }
  }
  if (gen != 0) {
    dispatch_async(s->queue, ^{
      if (s->media_fd >= 0 && s->media_serial == gen) s->DropMedia("backlog", true);
    });
    return MediaSend::Dropped;
  }
  dispatch_async(s->queue, ^{ s->FlushMedia(); });
  return MediaSend::Queued;
}

void SocketServer::ForgetMediaSid(const std::string& sid) {
  State* s = state_.get();
  std::lock_guard<std::mutex> lock(s->media_mu);
  s->media_backlog.Forget(sid);
  // Not yet started records of that sid go too; the front one stays only once it has started on the wire
  // (media_off > 0; its Sent is then ignored).
  bool keep_front = !s->media_out.empty() && s->media_off > 0;
  for (auto it = keep_front ? s->media_out.begin() + 1 : s->media_out.begin(); it != s->media_out.end();) {
    it = (*it)->sid == sid ? s->media_out.erase(it) : it + 1;
  }
}

void SocketServer::SendReply(std::string line) {
  std::shared_ptr<State> s = state_;
  auto shared = std::make_shared<std::string>(std::move(line));
  dispatch_async(s->queue, ^{ s->Enqueue(*shared, false); });
}

void SocketServer::SendEvent(std::string line) {
  std::shared_ptr<State> s = state_;
  auto shared = std::make_shared<std::string>(std::move(line));
  dispatch_async(s->queue, ^{ s->Enqueue(*shared, true); });
}

SocketServer::Stats SocketServer::GetStats() {
  State* s = state_.get();
  __block Stats st;
  dispatch_sync(s->queue, ^{
    st.events_shed = s->budget.total_dropped();
    st.accept_errors = s->accept_errors;
    st.auth_failures = s->auth_failures;
    st.pending = s->pending.size();
    st.queued = s->Queued();
    st.owner = s->owner_fd >= 0;
    st.media = s->media_fd >= 0;
    std::lock_guard<std::mutex> lock(s->media_mu);
    st.media_queued = s->media_backlog.Total();
    st.media_dropped = s->media_dropped;
    st.media_sids = s->media_backlog.Sids();
  });
  return st;
}

void SocketServer::Close() {
  State* s = state_.get();
  dispatch_sync(s->queue, ^{
    if (s->closed) return;
    s->closed = true;
    // Try to deliver what is queued (replies, events) before the owner goes.
    if (s->owner_fd >= 0 && s->out_off < s->outbuf.size()) {
      int flags = fcntl(s->owner_fd, F_GETFL);
      fcntl(s->owner_fd, F_SETFL, flags & ~O_NONBLOCK);
      timeval tv{1, 0};
      setsockopt(s->owner_fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
      s->Flush();
    }
    s->DropOwner("host closing", false);
    s->ClosePendingAll();
    if (s->accept_src) {
      dispatch_source_cancel(s->accept_src);  // closes listen_fd
      // A suspended source never runs its cancel handler: resume it so the descriptor closes.
      if (s->accept_suspended) dispatch_resume(s->accept_src);
      s->accept_suspended = false;
      s->accept_src = nil;
    } else if (s->listen_fd >= 0) {
      close(s->listen_fd);
    }
    s->listen_fd = -1;
    if (s->bound) {
      struct stat st{};
      if (lstat(s->path.c_str(), &st) == 0 && st.st_dev == s->dev && st.st_ino == s->ino) unlink(s->path.c_str());
      s->bound = false;
    }
  });
}

}  // namespace pbh
