#include "favicon.h"

#include <cctype>

#include "page_rules.h"

namespace pbh {

namespace {

// Case-insensitive prefix (ASCII).
bool StartsWithNoCase(const std::string& s, const char* prefix) {
  size_t i = 0;
  for (; prefix[i] != '\0'; i++) {
    if (i >= s.size()) return false;
    if (std::tolower(static_cast<unsigned char>(s[i])) != prefix[i]) return false;
  }
  return true;
}

}  // namespace

std::optional<std::string> PickFaviconUrl(const std::vector<std::string>& candidates, Origin origin,
                                          std::string_view allowed) {
  for (const std::string& url : candidates) {
    if (StartsWithNoCase(url, "data:image/")) {
      if (url.size() <= kMaxFaviconDataUrlBytes) return url;
      continue;
    }
    if (!IsHttpScheme(url) || url.size() > kMaxFaviconUrlBytes) continue;
    if (SubresourceVerdict(url, origin, allowed) == Verdict::Allow) return url;
  }
  return std::nullopt;
}

std::string Base64(const std::string& bytes) {
  static constexpr char kAlphabet[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string out;
  out.reserve((bytes.size() + 2) / 3 * 4);
  size_t i = 0;
  auto byte = [&](size_t k) { return static_cast<uint32_t>(static_cast<unsigned char>(bytes[k])); };
  for (; i + 3 <= bytes.size(); i += 3) {
    uint32_t n = (byte(i) << 16) | (byte(i + 1) << 8) | byte(i + 2);
    out += kAlphabet[(n >> 18) & 63];
    out += kAlphabet[(n >> 12) & 63];
    out += kAlphabet[(n >> 6) & 63];
    out += kAlphabet[n & 63];
  }
  size_t rest = bytes.size() - i;
  if (rest == 1) {
    uint32_t n = byte(i) << 16;
    out += kAlphabet[(n >> 18) & 63];
    out += kAlphabet[(n >> 12) & 63];
    out += "==";
  } else if (rest == 2) {
    uint32_t n = (byte(i) << 16) | (byte(i + 1) << 8);
    out += kAlphabet[(n >> 18) & 63];
    out += kAlphabet[(n >> 12) & 63];
    out += kAlphabet[(n >> 6) & 63];
    out += '=';
  }
  return out;
}

std::string FaviconPayload(const std::string& png, int width, int height) {
  static const std::string kSignature("\x89PNG\r\n\x1a\n", 8);
  if (width < 1 || height < 1 || width > kMaxFaviconPixels || height > kMaxFaviconPixels) return "";
  if (png.size() <= kSignature.size() || png.size() > kMaxFaviconPngBytes) return "";
  if (png.compare(0, kSignature.size(), kSignature) != 0) return "";
  return Base64(png);
}

}  // namespace pbh
