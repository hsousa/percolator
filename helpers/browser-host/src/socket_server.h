// The daemon's Unix socket (#322): one owner connection for the host's whole life. Foundation + dispatch only (no
// CEF/AppKit): unit tested by tests/socket_server_tests.mm.
// - Bind(): the parent dir must be a real dir owned by us with mode 0700; the socket is created 0600 (umask) and
//   chmod'ed 0600; listen(1). Never unlinks an existing path (the daemon removes a stale socket before launching).
// - Authentication (#341): a connection from our uid (LOCAL_PEERCRED) that passes the PeerVerifier (nullptr = skipped)
//   pends unauthenticated, with its own pre-auth timer; at most kMaxPending at once (another is accepted and closed).
//   Its first line must be `auth` with our token (ParseAuth, timingsafe_bcmp), within kMaxPreAuthLine bytes and the
//   timeout. Success: reply `ok` (no result), then on_owner_connected, then any pipelined lines as requests; it is the
//   owner for life and every other pending connection is closed. Failure (wrong uid, verifier, wrong token, another
//   line first, line over kMaxPreAuthLine, timeout, garbage then EOF): closed silently, nothing answered, counted in
//   auth_failures; kMaxAuthFailures in the server's lifetime -> on_auth_exhausted once and every connection refused
//   from then on. A connect + close with no byte sent (the launcher's liveness probe) is not a failure.
//   While owned, or after the owner left, every other connection is accepted and closed at once; it never replaces the
//   owner. accept() out of descriptors (EMFILE/ENFILE/ENOBUFS/ENOMEM): the accept source is suspended
//   kAcceptBackoffMs, then retried (no busy loop; the pending connection waits in the backlog).
// - Owner I/O on a private serial queue: lines split there and parsed with pbh::ParseRequest; a refused line is
//   logged, and answered `ok:false code=invalidRequest` when PeekRequestId finds its id; a line over max_line drops
//   the owner. A second `auth` is answered invalidRequest here (no re-auth). Requests are delivered on the main (CEF
//   UI) queue.
// - SendReply/SendEvent: thread-safe, non-blocking (queued, flushed when writable), budgeted by OutputBudget
//   (output_budget.h): events are shed past event_cap (one `events.dropped{count,reason:"backlog"}` once the backlog
//   drains to low_water), replies are never shed; past hard_cap the owner is dropped.
// - Owner EOF/error/drop -> on_owner_lost on the main queue (the host quits).
// - Close(): synchronous; closes everything and unlinks the socket only if the path is still our inode.
#pragma once

#include <sys/types.h>

#include <cstddef>
#include <cstdint>
#include <functional>
#include <memory>
#include <string>

#include "output_budget.h"
#include "peer_verify.h"
#include "protocol.h"

namespace pbh {

struct SocketLimits {
  size_t max_line = kMaxLine;
  OutputLimits output;
};

class SocketServer {
 public:
  static constexpr int64_t kAcceptBackoffMs = 100;
  static constexpr size_t kMaxPending = 4;     // unauthenticated connections at once
  static constexpr int kMaxAuthFailures = 3;   // in the server's lifetime, then on_auth_exhausted
  static constexpr double kPreAuthTimeout = 5;  // s from accept to a valid auth line

  struct Callbacks {
    std::function<void()> on_owner_connected;            // main queue, after the auth reply
    std::function<void(const Request&)> on_request;      // main queue
    std::function<void(const char* why)> on_owner_lost;  // main queue, at most once
    std::function<void()> on_auth_exhausted;             // main queue, at most once (the host quits)
  };
  struct Stats {
    uint64_t events_shed = 0;    // events dropped by the output budget, all time
    uint64_t accept_errors = 0;  // accept() failures for lack of descriptors/memory
    uint64_t auth_failures = 0;  // connections closed for failing authentication, all time
    size_t pending = 0;          // unauthenticated connections now
    size_t queued = 0;           // unsent bytes
    bool owner = false;
  };

  // token: 64 lowercase hex (ReadToken). verifier: borrowed, outlives the server; nullptr = no signature check.
  SocketServer(std::string token, PeerVerifier* verifier, double pre_auth_timeout = kPreAuthTimeout,
               const SocketLimits& limits = {});
  ~SocketServer();
  SocketServer(const SocketServer&) = delete;
  SocketServer& operator=(const SocketServer&) = delete;

  // Main thread, before CefInitialize (it changes the umask around bind). false + *error on failure.
  bool Bind(const std::string& path, std::string* error);
  // Starts accepting. Callbacks run on the main queue.
  void Start(Callbacks callbacks);
  // Tests only, before Start: replaces the same-uid (LOCAL_PEERCRED) check. Runs on the server queue.
  void SetSameUserCheckForTesting(std::function<bool(int fd)> check);
  // Any thread. One JSON line without its newline; dropped when there is no owner.
  void SendReply(std::string line);
  void SendEvent(std::string line);
  // Any thread except the server's own queue; idempotent.
  void Close();
  // Any thread except the server's own queue.
  Stats GetStats();

 private:
  struct State;
  std::shared_ptr<State> state_;
};

}  // namespace pbh
