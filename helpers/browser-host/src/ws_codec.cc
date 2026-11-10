#include "ws_codec.h"

#include <array>
#include <cctype>

namespace pbh {

namespace {

uint32_t Rol(uint32_t v, int n) { return (v << n) | (v >> (32 - n)); }

std::string Lower(std::string_view s) {
  std::string out(s);
  for (char& c : out) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
  return out;
}

std::string_view Trim(std::string_view s) {
  while (!s.empty() && (s.front() == ' ' || s.front() == '\t')) s.remove_prefix(1);
  while (!s.empty() && (s.back() == ' ' || s.back() == '\t')) s.remove_suffix(1);
  return s;
}

bool IsBase64Char(char c) {
  return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '+' || c == '/';
}

bool HasToken(std::string_view list, std::string_view token) {
  while (!list.empty()) {
    size_t comma = list.find(',');
    std::string_view t = Trim(list.substr(0, comma));
    if (Lower(t) == token) return true;
    if (comma == std::string_view::npos) break;
    list.remove_prefix(comma + 1);
  }
  return false;
}

}  // namespace

std::string Sha1(std::string_view bytes) {
  uint32_t h[5] = {0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0};
  std::string m(bytes);
  uint64_t bits = static_cast<uint64_t>(bytes.size()) * 8;
  m += static_cast<char>(0x80);
  while (m.size() % 64 != 56) m += '\0';
  for (int i = 7; i >= 0; i--) m += static_cast<char>((bits >> (i * 8)) & 0xff);
  for (size_t off = 0; off < m.size(); off += 64) {
    uint32_t w[80];
    for (size_t t = 0; t < 16; t++) {
      w[t] = 0;
      for (size_t k = 0; k < 4; k++) w[t] = (w[t] << 8) | static_cast<uint8_t>(m[off + t * 4 + k]);
    }
    for (size_t t = 16; t < 80; t++) w[t] = Rol(w[t - 3] ^ w[t - 8] ^ w[t - 14] ^ w[t - 16], 1);
    uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];
    for (size_t t = 0; t < 80; t++) {
      uint32_t f, k;
      if (t < 20) {
        f = (b & c) | (~b & d);
        k = 0x5A827999;
      } else if (t < 40) {
        f = b ^ c ^ d;
        k = 0x6ED9EBA1;
      } else if (t < 60) {
        f = (b & c) | (b & d) | (c & d);
        k = 0x8F1BBCDC;
      } else {
        f = b ^ c ^ d;
        k = 0xCA62C1D6;
      }
      uint32_t tmp = Rol(a, 5) + f + e + k + w[t];
      e = d;
      d = c;
      c = Rol(b, 30);
      b = a;
      a = tmp;
    }
    h[0] += a;
    h[1] += b;
    h[2] += c;
    h[3] += d;
    h[4] += e;
  }
  std::string out;
  for (uint32_t v : h) {
    for (int i = 3; i >= 0; i--) out += static_cast<char>((v >> (i * 8)) & 0xff);
  }
  return out;
}

std::string Base64(std::string_view bytes) {
  static const char* kAlphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string out;
  size_t i = 0;
  for (; i + 2 < bytes.size(); i += 3) {
    uint32_t v = (static_cast<uint32_t>(static_cast<uint8_t>(bytes[i])) << 16) |
                 (static_cast<uint32_t>(static_cast<uint8_t>(bytes[i + 1])) << 8) | static_cast<uint8_t>(bytes[i + 2]);
    out += kAlphabet[(v >> 18) & 63];
    out += kAlphabet[(v >> 12) & 63];
    out += kAlphabet[(v >> 6) & 63];
    out += kAlphabet[v & 63];
  }
  size_t rest = bytes.size() - i;
  if (rest > 0) {
    uint32_t v = static_cast<uint32_t>(static_cast<uint8_t>(bytes[i])) << 16;
    if (rest == 2) v |= static_cast<uint32_t>(static_cast<uint8_t>(bytes[i + 1])) << 8;
    out += kAlphabet[(v >> 18) & 63];
    out += kAlphabet[(v >> 12) & 63];
    out += rest == 2 ? kAlphabet[(v >> 6) & 63] : '=';
    out += '=';
  }
  return out;
}

size_t WsHeadEnd(std::string_view buf) {
  size_t p = buf.find("\r\n\r\n");
  return p == std::string_view::npos ? std::string_view::npos : p + 4;
}

std::optional<WsHandshake> ParseWsHandshake(std::string_view head) {
  size_t end = WsHeadEnd(head);
  if (end == std::string_view::npos || end != head.size() || head.size() > kMaxWsHead) return std::nullopt;
  head.remove_suffix(2);  // the blank line's CRLF; every line now ends in "\r\n"
  size_t eol = head.find("\r\n");
  std::string_view request = head.substr(0, eol);
  head.remove_prefix(eol + 2);
  size_t s1 = request.find(' ');
  size_t s2 = s1 == std::string_view::npos ? s1 : request.find(' ', s1 + 1);
  if (s2 == std::string_view::npos || request.find(' ', s2 + 1) != std::string_view::npos) return std::nullopt;
  if (request.substr(0, s1) != "GET" || request.substr(s2 + 1) != "HTTP/1.1") return std::nullopt;
  WsHandshake h;
  h.path = std::string(request.substr(s1 + 1, s2 - s1 - 1));
  if (h.path.empty() || h.path[0] != '/') return std::nullopt;
  std::string upgrade, connection, version;
  bool have_upgrade = false, have_connection = false, have_version = false, have_key = false;
  int count = 0;
  while (!head.empty()) {
    eol = head.find("\r\n");
    std::string_view line = head.substr(0, eol);
    head.remove_prefix(eol + 2);
    if (++count > 64) return std::nullopt;
    size_t colon = line.find(':');
    if (colon == std::string_view::npos || colon == 0) return std::nullopt;
    std::string_view raw_name = line.substr(0, colon);
    for (char c : raw_name) {
      if (c == ' ' || c == '\t') return std::nullopt;
    }
    std::string name = Lower(raw_name);
    std::string value(Trim(line.substr(colon + 1)));
    auto once = [&](bool& seen, std::string& into) {
      if (seen) return false;
      seen = true;
      into = value;
      return true;
    };
    bool ok = true;
    if (name == "upgrade") ok = once(have_upgrade, upgrade);
    else if (name == "connection") ok = once(have_connection, connection);
    else if (name == "sec-websocket-version") ok = once(have_version, version);
    else if (name == "sec-websocket-key") ok = once(have_key, h.key);
    if (!ok) return std::nullopt;
  }
  if (!have_upgrade || Lower(upgrade) != "websocket") return std::nullopt;
  if (!have_connection || !HasToken(connection, "upgrade")) return std::nullopt;
  if (!have_version || version != "13") return std::nullopt;
  if (!have_key || h.key.size() != 24 || h.key[22] != '=' || h.key[23] != '=') return std::nullopt;
  for (size_t i = 0; i < 22; i++) {
    if (!IsBase64Char(h.key[i])) return std::nullopt;
  }
  return h;
}

std::string WebSocketAccept(std::string_view key) {
  std::string k(key);
  k += "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
  return Base64(Sha1(k));
}

std::string WsAcceptResponse(std::string_view key) {
  return "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " +
         WebSocketAccept(key) + "\r\n\r\n";
}

std::string WsFrame(WsOpcode op, std::string_view payload) {
  std::string f;
  f += static_cast<char>(0x80 | static_cast<uint8_t>(op));
  uint64_t n = payload.size();
  if (n < 126) {
    f += static_cast<char>(n);
  } else if (n < 65536) {
    f += static_cast<char>(126);
    f += static_cast<char>((n >> 8) & 0xff);
    f += static_cast<char>(n & 0xff);
  } else {
    f += static_cast<char>(127);
    for (int i = 7; i >= 0; i--) f += static_cast<char>((n >> (i * 8)) & 0xff);
  }
  f += payload;
  return f;
}

bool WsDecoder::Feed(std::string_view bytes, std::vector<Message>* out) {
  if (failed_) return false;
  buf_.append(bytes);
  size_t pos = 0;
  auto fail = [&] {
    failed_ = true;
    buf_.clear();
    message_.clear();
    return false;
  };
  for (;;) {
    size_t avail = buf_.size() - pos;
    if (avail < 2) break;
    uint8_t b0 = static_cast<uint8_t>(buf_[pos]), b1 = static_cast<uint8_t>(buf_[pos + 1]);
    bool fin = b0 & 0x80;
    uint8_t op = b0 & 0x0f;
    if ((b0 & 0x70) || !(b1 & 0x80)) return fail();
    uint64_t len = b1 & 0x7f;
    size_t header = 2;
    if (len == 126) {
      if (avail < 4) break;
      len = (static_cast<uint64_t>(static_cast<uint8_t>(buf_[pos + 2])) << 8) | static_cast<uint8_t>(buf_[pos + 3]);
      header = 4;
    } else if (len == 127) {
      if (avail < 10) break;
      len = 0;
      for (size_t i = 0; i < 8; i++) len = (len << 8) | static_cast<uint8_t>(buf_[pos + 2 + i]);
      if (len >> 63) return fail();
      header = 10;
    }
    bool control = op >= 8;
    if (control) {
      if (op != 8 && op != 9 && op != 10) return fail();
      if (!fin || len > 125) return fail();
    } else {
      if (op == 1) {
        if (fragmented_) return fail();
      } else if (op == 0) {
        if (!fragmented_) return fail();
      } else {
        return fail();  // binary and reserved data opcodes
      }
      if (len > kMaxWsMessage || message_.size() + len > kMaxWsMessage) return fail();
    }
    size_t need = header + 4 + static_cast<size_t>(len);
    if (avail < need) break;
    const char* mask = buf_.data() + pos + header;
    std::string payload(buf_.data() + pos + header + 4, static_cast<size_t>(len));
    for (size_t i = 0; i < payload.size(); i++) payload[i] = static_cast<char>(payload[i] ^ mask[i % 4]);
    pos += need;
    if (control) {
      out->push_back({static_cast<WsOpcode>(op), std::move(payload)});
      continue;
    }
    message_ += payload;
    if (fin) {
      out->push_back({WsOpcode::Text, std::move(message_)});
      message_.clear();
      fragmented_ = false;
    } else {
      fragmented_ = true;
    }
  }
  buf_.erase(0, pos);
  return true;
}

}  // namespace pbh
