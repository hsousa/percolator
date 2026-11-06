// The daemon's Unix socket (#322): one owner connection for the host's whole life. Foundation + dispatch only (no
// CEF/AppKit): unit tested by tests/socket_server_tests.mm.
// - Bind(): the parent dir must be a real dir owned by us with mode 0700; the socket is created 0600 (umask) and
//   chmod'ed 0600; listen(1). Never unlinks an existing path (the daemon removes a stale socket before launching).
// - The first connection from our uid (LOCAL_PEERCRED) becomes the owner. While owned, or after the owner left, every
//   other connection is accepted and closed at once; it never replaces the owner. A wrong-uid peer is closed too.
//   accept() out of descriptors (EMFILE/ENFILE/ENOBUFS/ENOMEM): the accept source is suspended kAcceptBackoffMs, then
//   retried (no busy loop; the pending connection waits in the backlog).
// - Owner I/O on a private serial queue: lines split there and parsed with pbh::ParseRequest; a refused line is
//   logged, and answered `ok:false code=invalidRequest` when PeekRequestId finds its id; a line over max_line drops
//   the owner. Requests are delivered on the main (CEF UI) queue.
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
#include "protocol.h"

namespace pbh {

struct SocketLimits {
  size_t max_line = kMaxLine;
  OutputLimits output;
};

class SocketServer {
 public:
  static constexpr int64_t kAcceptBackoffMs = 100;

  struct Callbacks {
    std::function<void()> on_owner_connected;            // main queue
    std::function<void(const Request&)> on_request;      // main queue
    std::function<void(const char* why)> on_owner_lost;  // main queue, at most once
  };
  struct Stats {
    uint64_t events_shed = 0;    // events dropped by the output budget, all time
    uint64_t accept_errors = 0;  // accept() failures for lack of descriptors/memory
    size_t queued = 0;           // unsent bytes
    bool owner = false;
  };

  SocketServer();
  explicit SocketServer(const SocketLimits& limits);
  ~SocketServer();
  SocketServer(const SocketServer&) = delete;
  SocketServer& operator=(const SocketServer&) = delete;

  // Main thread, before CefInitialize (it changes the umask around bind). false + *error on failure.
  bool Bind(const std::string& path, std::string* error);
  // Starts accepting. Callbacks run on the main queue.
  void Start(Callbacks callbacks);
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
