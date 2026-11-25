// Page favicons (#398), pure C++20: which candidate the tab fetches and what the `favicon{url,png}` event carries.
// tab.mm: OnFaviconURLChange -> PickFaviconUrl (nothing = `png:""`) -> CefBrowserHost::DownloadImage(is_favicon: no
// cookies, kFaviconImageSize, cache allowed; the request is RT_FAVICON, so OnBeforeResourceLoad classifies it and its
// redirects like any subresource) -> CefImage::GetAsPNG(2x) -> FaviconPayload. The daemon re-checks the PNG.
#pragma once

#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <vector>

#include "policy.h"

namespace pbh {

inline constexpr size_t kMaxFaviconPngBytes = 16384;          // = Swift BrowserFavicon.maxBytes
inline constexpr uint32_t kFaviconImageSize = 32;             // DownloadImage max_image_size (DIP)
inline constexpr int kMaxFaviconPixels = 64;                  // per side of the encoded PNG
inline constexpr size_t kMaxFaviconUrlBytes = 2048;           // http(s) candidate
inline constexpr size_t kMaxFaviconDataUrlBytes = 256 * 1024;  // data:image/… candidate

// The first candidate the tab may fetch: http(s) <= kMaxFaviconUrlBytes that SubresourceVerdict allows for `origin`
// (agent: no private host but the page's own; nobody: link-local), or data:image/… <= kMaxFaviconDataUrlBytes. Every other scheme
// (blob, file, javascript, chrome, relative, …) is skipped. nullopt = none.
std::optional<std::string> PickFaviconUrl(const std::vector<std::string>& candidates, Origin origin,
                                          std::string_view allowed = {});

// Standard base64 with padding.
std::string Base64(const std::string& bytes);

// The event's `png`: base64 of a PNG (signature checked) of 1…kMaxFaviconPixels per side and at most
// kMaxFaviconPngBytes; "" otherwise (= no favicon).
std::string FaviconPayload(const std::string& png, int width, int height);

}  // namespace pbh
