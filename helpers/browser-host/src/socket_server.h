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
//   auth_failures. One exception (#1260): a verifier refusal writes kPeerRefusedLine before closing, so the daemon
//   reports its own signature as the cause instead of a crash (the peer learns nothing it can't check itself; the
//   token stays the gate); kMaxAuthFailures in the server's lifetime -> on_auth_exhausted once and every connection refused
//   from then on. A connect + close with no byte sent (the launcher's liveness probe) is not a failure.
//   After the owner left every connection is accepted and closed at once; nothing ever replaces the owner.
//   accept() out of descriptors (EMFILE/ENFILE/ENOBUFS/ENOMEM): the accept source is suspended
//   kAcceptBackoffMs, then retried (no busy loop; the pending connection waits in the backlog).
// - Owner I/O on a private serial queue: lines split there and parsed with pbh::ParseRequest; a refused line is
//   logged, and answered `ok:false code=invalidRequest` when PeekRequestId finds its id; a line over max_line drops
//   the owner. A second `auth` is answered invalidRequest here (no re-auth). Requests are delivered on the main (CEF
//   UI) queue.
// - SendReply/SendEvent: thread-safe, non-blocking (queued, flushed when writable), budgeted by OutputBudget
//   (output_budget.h): events are shed past event_cap (one `events.dropped{count,reason:"backlog"}` once the backlog
//   drains to low_water), replies are never shed; past hard_cap the owner is dropped.
// - Media connection (#317, spec 2026-11-09-browser-remote-media decision 1: a second binary connection, not NDJSON
//   events): while owned, ONE more connection may pend (the media candidate; any other is accepted and closed at once,
//   not counted). It authenticates like the owner (same uid, verifier, `auth` line, pre-auth timer, failures counted),
//   gets `{"id":N,"ok":true}`, then its next line must be `media` with no args (else closed + counted) -> reply
//   `{"id":M,"ok":true,"result":{"media":"ready"}}` -> on_media_ready. A newer media connection replaces the current
//   one (old closed, on_media_lost("replaced")). Daemon -> host: NDJSON control lines (ParseRequest; refused = logged
//   and dropped, never answered; line over kMaxMediaControlLine drops the media connection) -> on_media_control.
//   Host -> daemon: binary records (media_channel.h) via SendMedia, written whole and in order, per-sid accounting
//   by MediaBacklog (2 MiB per sid: drop, Lost once, readmit on a keyframe); past 64 MiB in all the media connection
//   is dropped (on_media_lost("backlog")). A record flagged ended, once written whole, forgets its sid's accounting
//   (the sid's last record: nothing of it is on the wire any more). Media EOF/error -> on_media_lost; the owner keeps running. `media` sent on
//   the owner connection = invalidRequest (socket layer). Owner gone -> media closed (on_media_lost("owner lost")).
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
  // Written to a peer the PeerVerifier refused, then closed (#1260). Twin: `HostAuth.peerRefusedCode` (Swift).
  static constexpr const char* kPeerRefusedLine =
      "{\"id\":0,\"ok\":false,\"code\":\"peerRefused\",\"message\":\"peer code signature rejected\"}\n";
  static constexpr int kMaxAuthFailures = 3;   // in the server's lifetime, then on_auth_exhausted
  static constexpr double kPreAuthTimeout = 5;  // s from accept to a valid auth line (media: to the `media` line)
  static constexpr size_t kMaxMediaControlLine = size_t{64} << 10;  // longer drops the media connection

  struct Callbacks {
    std::function<void()> on_owner_connected;            // main queue, after the auth reply
    std::function<void(const Request&)> on_request;      // main queue
    std::function<void(const char* why)> on_owner_lost;  // main queue, at most once
    std::function<void()> on_auth_exhausted;             // main queue, at most once (the host quits)
    std::function<void()> on_media_ready;                     // main queue, media handshake answered
    std::function<void(const Request&)> on_media_control;     // main queue, one parsed control line
    std::function<void(const char* why)> on_media_lost;       // main queue, media connection gone (owner keeps running)
  };
  enum class MediaSend { Queued, Dropped, Lost, NoChannel };
  struct Stats {
    uint64_t events_shed = 0;    // events dropped by the output budget, all time
    uint64_t accept_errors = 0;  // accept() failures for lack of descriptors/memory
    uint64_t auth_failures = 0;  // connections closed for failing authentication, all time
    size_t pending = 0;          // unauthenticated connections now
    size_t queued = 0;           // unsent bytes
    bool owner = false;
    bool media = false;         // a media connection is live
    size_t media_queued = 0;    // unsent media record bytes (MediaBacklog::Total)
    uint64_t media_dropped = 0;  // records refused by SendMedia (Dropped + Lost), all time
    size_t media_sids = 0;       // sids with backlog state (an ended sid's goes once its ended record is written)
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
  // Any thread. One encoded record (EncodeMediaRecord). Lost: this sid crossed kMediaLostAt (its frames drop until a
  // keyframe is admitted): the caller asks that session's encoder for a keyframe. Dropped also when this record took
  // the connection past kMediaDropConnectionAt (the connection is dropped). Never blocks on the socket.
  MediaSend SendMedia(const std::string& sid, std::string record, bool keyframe);
  // Any thread; a stopped session's accounting and its records not yet started on the socket.
  void ForgetMediaSid(const std::string& sid);
  // Any thread except the server's own queue; idempotent.
  void Close();
  // Any thread except the server's own queue.
  Stats GetStats();

 private:
  struct State;
  std::shared_ptr<State> state_;
};

}  // namespace pbh
