// A Page.screencastFrame's picture, read fast (#1528; pure, media_tests.cc). A 2560x1600 PNG of dense text took 30 ms through
// NSJSONSerialization, base64 and ImageIO, under 15 ms here. Anything unexpected is refused: the caller takes the slow way.
#pragma once

#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>

namespace pbh {

// The event's params without parsing the picture: its base64 (a view into `params`), and the rest as a small JSON object.
struct CastMessage {
  std::string_view base64;
  std::string rest;
};
std::optional<CastMessage> SplitCastMessage(std::string_view params);

// Chromium's cast PNG: 8-bit RGB or RGBA, not interlaced, rows filtered None, Sub or Up. Checksums are not checked.
struct CastPng {
  int width = 0, height = 0;
  int channels = 3;
};
std::optional<CastPng> CastPngInfo(std::string_view png);
// The top-left `width` x `height` of it as BGRA (alpha 255) into rows of `stride` bytes. False = nothing usable in `out`.
bool DecodeCastPng(std::string_view png, int width, int height, uint8_t* out, size_t stride);

}  // namespace pbh
