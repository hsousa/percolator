// Strict UTF-8 decoding shared by policy.cc and protocol.cc (internal).
#pragma once

#include <cstddef>
#include <cstdint>
#include <string_view>

namespace pbh::utf8 {

// Decodes one code point at s[i] and advances i. Strict (Unicode Table 3-7): no overlongs, no surrogates,
// <= U+10FFFF. On an ill-formed sequence returns false and advances past its maximal subpart (>= 1 byte),
// so callers emitting U+FFFD per failure match the Unicode/WHATWG replacement practice.
inline bool Next(std::string_view s, size_t& i, uint32_t& cp) {
  auto byte = [&](size_t k) { return static_cast<uint8_t>(s[k]); };
  uint8_t b0 = byte(i);
  if (b0 < 0x80) {
    cp = b0;
    ++i;
    return true;
  }
  size_t extra = 0;
  uint8_t lo = 0x80, hi = 0xBF;
  if (b0 >= 0xC2 && b0 <= 0xDF) {
    extra = 1;
    cp = b0 & 0x1Fu;
  } else if (b0 >= 0xE0 && b0 <= 0xEF) {
    extra = 2;
    cp = b0 & 0x0Fu;
    if (b0 == 0xE0) lo = 0xA0;
    if (b0 == 0xED) hi = 0x9F;
  } else if (b0 >= 0xF0 && b0 <= 0xF4) {
    extra = 3;
    cp = b0 & 0x07u;
    if (b0 == 0xF0) lo = 0x90;
    if (b0 == 0xF4) hi = 0x8F;
  } else {
    ++i;
    return false;
  }
  ++i;
  for (size_t k = 0; k < extra; ++k) {
    uint8_t first = k == 0 ? lo : 0x80, last = k == 0 ? hi : 0xBF;
    if (i >= s.size() || byte(i) < first || byte(i) > last) return false;  // maximal subpart consumed
    cp = (cp << 6) | (byte(i) & 0x3Fu);
    ++i;
  }
  return true;
}

}  // namespace pbh::utf8
