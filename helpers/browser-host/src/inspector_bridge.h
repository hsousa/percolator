// The inspector frontends' WebSocket listener (#415, ADR 0003): the host's one TCP listener, the stated exception to
// "no debugging port". Foundation + dispatch only (no CEF/AppKit): unit tested by tests/inspector_bridge_tests.mm.
// - 127.0.0.1, kernel-chosen port, started by the first Open (lazily), closed by CloseAll / the destructor.
// - Not Chromium's remote debugging port: no /json, no target list. One path per open inspector
//   (inspector_secret.h: 128-bit secret, constant-time compare, accepted once). A connection whose head is malformed or
//   over kMaxWsHead, names any other path, a path already used or revoked, or does not finish its handshake within the
//   timeout is closed without a byte written (counted in refused). At most kMaxPending connections handshake at once:
//   a new one closes the oldest (another local process holding every slot cannot lock the frontend out). The secret
//   is never logged.
// - After the 101 reply the connection belongs to its surface: text messages -> on_message, ping -> pong, a close
//   frame, EOF, an error, a protocol error (ws_codec.h WsDecoder) or an unsent backlog past kMaxBacklog -> on_closed.
// - Callbacks run on the main queue and carry the Open generation: a callback whose gen is no longer the surface's
//   current one (closed or reopened meanwhile) must be ignored by the caller. Close never calls on_closed.
// - State lives on a private serial queue; Open/Close/CloseAll/GetStats block on it (never call them from it).
#pragma once

#include <cstddef>
#include <cstdint>
#include <functional>
#include <memory>
#include <optional>
#include <string>

namespace pbh {

class InspectorBridge {
 public:
  static constexpr size_t kMaxPending = 8;
  static constexpr double kHandshakeTimeout = 5;           // s from accept to a complete, valid head
  static constexpr size_t kMaxBacklog = size_t{128} << 20;  // unsent bytes per connection

  struct Callbacks {
    std::function<void(const std::string& surface, uint64_t gen, std::string message)> on_message;
    std::function<void(const std::string& surface, uint64_t gen, const char* why)> on_closed;
  };
  struct Ticket {
    int port = 0;
    std::string path;  // kInspectorPathPrefix + secret: put only into the frontend URL
    uint64_t gen = 0;
  };
  struct Stats {
    bool listening = false;
    size_t pending = 0;      // connections still handshaking
    size_t connected = 0;    // frontends attached
    uint64_t accepted = 0;   // handshakes accepted, all time
    uint64_t refused = 0;    // connections closed without a reply, all time
  };
  // random: fills n bytes (tests); default arc4random_buf.
  using RandomFn = std::function<void(uint8_t* bytes, size_t n)>;

  explicit InspectorBridge(Callbacks callbacks, RandomFn random = nullptr,
                           double handshake_timeout = kHandshakeTimeout);
  ~InspectorBridge();
  InspectorBridge(const InspectorBridge&) = delete;
  InspectorBridge& operator=(const InspectorBridge&) = delete;

  // A new secret for the surface (its previous secret and connection, if any, are dropped silently). nullopt: the
  // listener could not start.
  std::optional<Ticket> Open(const std::string& surface);
  // Revokes the surface's secret and closes its connection (no on_closed).
  void Close(const std::string& surface);
  // Any thread. One text message to the surface's frontend; dropped when none is attached.
  void Send(const std::string& surface, std::string message);
  // Every connection and the listener; Open starts it again.
  void CloseAll();
  Stats GetStats();

 private:
  struct State;
  std::shared_ptr<State> state_;
};

}  // namespace pbh
