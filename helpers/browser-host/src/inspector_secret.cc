#include "inspector_secret.h"

namespace pbh {

std::string InspectorSurfaceId(std::string_view tab) {
  std::string id(tab);
  id += kInspectorSuffix;
  return id;
}

std::optional<std::string> InspectorOwner(std::string_view surface) {
  if (surface.size() <= kInspectorSuffix.size()) return std::nullopt;
  if (surface.substr(surface.size() - kInspectorSuffix.size()) != kInspectorSuffix) return std::nullopt;
  std::string_view tab = surface.substr(0, surface.size() - kInspectorSuffix.size());
  if (!IsValidTabId(tab)) return std::nullopt;
  return std::string(tab);
}

bool IsValidTabId(std::string_view id) { return !id.empty() && id.find('#') == std::string_view::npos; }

std::string SecretHex(const uint8_t (&bytes)[kInspectorSecretBytes]) {
  static const char* kDigits = "0123456789abcdef";
  std::string s;
  for (uint8_t b : bytes) {
    s += kDigits[b >> 4];
    s += kDigits[b & 15];
  }
  return s;
}

bool ConstantTimeEqual(std::string_view a, std::string_view b) {
  if (a.size() != b.size()) return false;
  unsigned char diff = 0;
  for (size_t i = 0; i < a.size(); i++) diff = static_cast<unsigned char>(diff | (a[i] ^ b[i]));
  return diff == 0;
}

std::string InspectorFrontendUrl(int port, std::string_view path) {
  std::string url = "devtools://devtools/bundled/devtools_app.html?ws=127.0.0.1:" + std::to_string(port);
  url += path;
  return url;
}

std::string InspectorSecrets::Add(const std::string& surface, const uint8_t (&bytes)[kInspectorSecretBytes]) {
  std::string hex = SecretHex(bytes);
  secrets_[surface] = hex;
  return std::string(kInspectorPathPrefix) + hex;
}

std::optional<std::string> InspectorSecrets::Claim(std::string_view path) {
  if (path.size() != kInspectorPathPrefix.size() + 2 * kInspectorSecretBytes) return std::nullopt;
  if (path.substr(0, kInspectorPathPrefix.size()) != kInspectorPathPrefix) return std::nullopt;
  std::string_view hex = path.substr(kInspectorPathPrefix.size());
  // Every live secret is compared (no early exit), so the time says nothing about which one, or how much, matched.
  const std::string* match = nullptr;
  for (const auto& [surface, secret] : secrets_) {
    if (ConstantTimeEqual(hex, secret)) match = &surface;
  }
  if (!match) return std::nullopt;
  std::string surface = *match;
  secrets_.erase(surface);
  return surface;
}

void InspectorSecrets::Remove(const std::string& surface) { secrets_.erase(surface); }

}  // namespace pbh
