// WebSocket server side for the inspector bridge (#415, RFC 6455): SHA-1, base64, the opening handshake, frames.
// Pure C++20 (std only); unit tested by tests/inspector_tests.cc. inspector_bridge.mm does the I/O.
#pragma once

#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace pbh {

std::string Sha1(std::string_view bytes);  // 20 raw bytes
std::string Base64(std::string_view bytes);  // standard alphabet, padded

// Longest request head (through the blank line); longer closes the connection.
inline constexpr size_t kMaxWsHead = 8192;
// Longest assembled frontend message; longer closes the connection.
inline constexpr size_t kMaxWsMessage = size_t{64} << 20;

// Offset just past the head's "\r\n\r\n", or npos when not complete yet.
size_t WsHeadEnd(std::string_view buf);

struct WsHandshake {
  std::string path;  // request target, as sent
  std::string key;   // Sec-WebSocket-Key
};
// A complete head (WsHeadEnd). Requires `GET <target> HTTP/1.1`, header names case-insensitive, at most 64 headers,
// Upgrade: websocket, a Connection token `upgrade`, Sec-WebSocket-Version: 13, Sec-WebSocket-Key = base64 of 16 bytes
// (24 chars). nullopt = refused (the bridge closes without a reply).
std::optional<WsHandshake> ParseWsHandshake(std::string_view head);

// base64(SHA-1(key + RFC 6455 GUID)).
std::string WebSocketAccept(std::string_view key);
// The 101 Switching Protocols response for `key`.
std::string WsAcceptResponse(std::string_view key);

enum class WsOpcode : uint8_t { Continuation = 0, Text = 1, Binary = 2, Close = 8, Ping = 9, Pong = 10 };

// One server frame: FIN, unmasked.
std::string WsFrame(WsOpcode op, std::string_view payload);

// Client frames in, whole messages out. Errors (the bridge closes the connection): an unmasked frame, RSV bits, an
// unknown or binary opcode, a control frame fragmented or over 125 bytes, a continuation with nothing started, a new
// data frame while one is fragmented, a length with the top bit set, a message over kMaxWsMessage.
class WsDecoder {
 public:
  struct Message {
    WsOpcode op;  // Text (assembled), Ping, Pong, Close
    std::string payload;
  };
  // false = protocol error (nothing more is decoded). Complete messages are appended to *out.
  bool Feed(std::string_view bytes, std::vector<Message>* out);

 private:
  std::string buf_;
  std::string message_;
  bool fragmented_ = false;
  bool failed_ = false;
};

}  // namespace pbh
