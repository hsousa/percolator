// PNGs as Chromium's screencast writes them (#1528), and broken ones: every chunk and row filter is the test's choice.
#pragma once

#include <zlib.h>

#include <algorithm>
#include <cstdint>
#include <string>
#include <vector>

namespace pbh_test {

struct PngSpec {
  int width = 0, height = 0, channels = 3;
  std::vector<uint8_t> filters = {2};  // of row y: filters[y % size], 0 None, 1 Sub, 2 Up (others are only named, not applied)
  size_t idat = 1000;                  // bytes in an IDAT chunk
  uint8_t depth = 8, interlace = 0;
};

inline void PutBe32(std::string* out, size_t v) {
  for (int shift = 24; shift >= 0; shift -= 8) out->push_back(static_cast<char>(v >> shift & 0xff));
}

inline void PutChunk(std::string* out, std::string type, const std::string& data) {
  PutBe32(out, data.size());
  type += data;
  *out += type;
  PutBe32(out, crc32(0, reinterpret_cast<const Bytef*>(type.data()), static_cast<uInt>(type.size())));
}

// `pixels`: rows of width * channels bytes.
inline std::string MakePng(const PngSpec& s, const std::vector<uint8_t>& pixels) {
  const size_t channels = static_cast<size_t>(s.channels), row = static_cast<size_t>(s.width) * channels;
  std::string raw;
  for (size_t y = 0; y < static_cast<size_t>(s.height); y++) {
    uint8_t filter = s.filters[y % s.filters.size()];
    raw.push_back(static_cast<char>(filter));
    for (size_t i = 0; i < row; i++) {
      size_t at = y * row + i;
      int before = filter == 1 && i >= channels ? pixels[at - channels] : filter == 2 && y > 0 ? pixels[at - row] : 0;
      raw.push_back(static_cast<char>(pixels[at] - before));
    }
  }
  uLongf size = compressBound(static_cast<uLong>(raw.size()));
  std::string packed(size, 0);
  compress2(reinterpret_cast<Bytef*>(packed.data()), &size, reinterpret_cast<const Bytef*>(raw.data()), static_cast<uLong>(raw.size()), 1);
  packed.resize(size);
  std::string head;
  PutBe32(&head, static_cast<size_t>(s.width));
  PutBe32(&head, static_cast<size_t>(s.height));
  head += {static_cast<char>(s.depth), static_cast<char>(s.channels == 4 ? 6 : 2), 0, 0, static_cast<char>(s.interlace)};
  std::string png("\x89PNG\r\n\x1a\n", 8);
  PutChunk(&png, "IHDR", head);
  PutChunk(&png, "tEXt", "a chunk to skip");
  PutChunk(&png, "IDAT", "");
  for (size_t at = 0; at < packed.size(); at += s.idat) PutChunk(&png, "IDAT", packed.substr(at, s.idat));
  PutChunk(&png, "IEND", "");
  return png;
}

}  // namespace pbh_test
