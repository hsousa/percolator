#include "cast_frame.h"

#include <zlib.h>

#include <algorithm>
#include <cstring>
#include <vector>

namespace pbh {
namespace {

constexpr std::string_view kSignature("\x89PNG\r\n\x1a\n", 8);
constexpr int kMaxSide = 16384;

uint32_t Be32(const char* p) {
  const auto* u = reinterpret_cast<const uint8_t*>(p);
  return uint32_t{u[0]} << 24 | uint32_t{u[1]} << 16 | uint32_t{u[2]} << 8 | u[3];
}

// The chunk at `at`, which moves past it.
bool NextChunk(std::string_view png, size_t* at, std::string_view* type, std::string_view* data) {
  if (png.size() - *at < 12) return false;
  size_t length = Be32(png.data() + *at);
  if (length > png.size() - *at - 12) return false;
  *type = png.substr(*at + 4, 4);
  *data = png.substr(*at + 8, length);
  *at += length + 12;
  return true;
}

bool Unfilter(uint8_t filter, uint8_t* row, const uint8_t* above, size_t bytes, size_t channels) {
  switch (filter) {
    case 0: return true;
    case 1:
      for (size_t i = channels; i < bytes; i++) row[i] = static_cast<uint8_t>(row[i] + row[i - channels]);
      return true;
    case 2:
      for (size_t i = 0; i < bytes; i++) row[i] = static_cast<uint8_t>(row[i] + above[i]);
      return true;
    default: return false;
  }
}

template <size_t kChannels>
void ToBgra(const uint8_t* in, uint8_t* out, size_t pixels) {
  for (size_t x = 0; x < pixels; x++) {
    out[x * 4] = in[x * kChannels + 2];
    out[x * 4 + 1] = in[x * kChannels + 1];
    out[x * 4 + 2] = in[x * kChannels];
    out[x * 4 + 3] = 255;
  }
}

}  // namespace

std::optional<CastMessage> SplitCastMessage(std::string_view params) {
  constexpr std::string_view kStart = "{\"data\":\"";
  if (!params.starts_with(kStart)) return std::nullopt;
  params.remove_prefix(kStart.size());
  size_t end = params.find('"');
  if (end == 0 || end == std::string_view::npos) return std::nullopt;
  std::string_view after = params.substr(end + 1);
  if (!after.starts_with(',') || params[end - 1] == '\\') return std::nullopt;
  return CastMessage{params.substr(0, end), "{" + std::string(after.substr(1))};
}

std::optional<CastPng> CastPngInfo(std::string_view png) {
  if (!png.starts_with(kSignature)) return std::nullopt;
  size_t at = kSignature.size();
  std::string_view type, data;
  if (!NextChunk(png, &at, &type, &data) || type != "IHDR" || data.size() != 13) return std::nullopt;
  uint32_t w = Be32(data.data()), h = Be32(data.data() + 4);
  if (w < 1 || h < 1 || w > kMaxSide || h > kMaxSide) return std::nullopt;
  if (data[8] != 8 || (data[9] != 2 && data[9] != 6) || data[10] != 0 || data[11] != 0 || data[12] != 0) return std::nullopt;
  return CastPng{static_cast<int>(w), static_cast<int>(h), data[9] == 2 ? 3 : 4};
}

bool DecodeCastPng(std::string_view png, int width, int height, uint8_t* out, size_t stride) {
  std::optional<CastPng> info = CastPngInfo(png);
  if (!info || width < 1 || height < 1 || width > info->width || height > info->height || stride < static_cast<size_t>(width) * 4) return false;
  const size_t channels = static_cast<size_t>(info->channels), bytes = static_cast<size_t>(info->width) * channels;
  // Some rows at a time, so each is still in the cache for its filter and conversion.
  constexpr size_t kRows = 32;
  std::vector<uint8_t> band((bytes + 1) * kRows), above(bytes, 0);

  z_stream z{};
  if (inflateInit(&z) != Z_OK) return false;
  size_t at = kSignature.size();
  std::string_view type, data;
  bool ok = true;
  for (size_t y = 0; ok && y < static_cast<size_t>(height);) {
    const size_t rows = std::min(kRows, static_cast<size_t>(height) - y);
    z.next_out = band.data();
    z.avail_out = static_cast<uInt>((bytes + 1) * rows);
    while (ok && z.avail_out > 0) {
      if (z.avail_in == 0) {
        do ok = NextChunk(png, &at, &type, &data) && type != "IEND";
        while (ok && (type != "IDAT" || data.empty()));
        if (!ok) break;
        z.next_in = const_cast<Bytef*>(reinterpret_cast<const Bytef*>(data.data()));
        z.avail_in = static_cast<uInt>(data.size());
      }
      int r = inflate(&z, Z_NO_FLUSH);
      ok = r == Z_OK || (r == Z_STREAM_END && z.avail_out == 0);
    }
    for (size_t i = 0; ok && i < rows; i++, y++) {
      uint8_t* row = band.data() + i * (bytes + 1) + 1;
      ok = Unfilter(row[-1], row, i > 0 ? row - (bytes + 1) : above.data(), bytes, channels);
      if (!ok) break;
      uint8_t* to = out + y * stride;
      channels == 3 ? ToBgra<3>(row, to, static_cast<size_t>(width)) : ToBgra<4>(row, to, static_cast<size_t>(width));
    }
    if (ok) std::memcpy(above.data(), band.data() + (rows - 1) * (bytes + 1) + 1, bytes);
  }
  inflateEnd(&z);
  return ok;
}

}  // namespace pbh
