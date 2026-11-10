// Inspector surfaces and their WebSocket secrets (#415, ADR 0003). Pure C++20 (std only); unit tested by
// tests/inspector_tests.cc.
// - A surface id is `<tab>` + kInspectorSuffix; tab ids never contain '#' (tab.create refuses them).
// - One path per inspector: kInspectorPathPrefix + 32 lowercase hex (128 random bits). Claim compares in constant time
//   against every live secret and removes the match (accepted once). A secret never appears in a log line or event.
#pragma once

#include <cstddef>
#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <string_view>

namespace pbh {

inline constexpr std::string_view kInspectorSuffix = "#inspector";
inline constexpr std::string_view kInspectorPathPrefix = "/inspector/";
inline constexpr size_t kInspectorSecretBytes = 16;

// `inspector.closed{reason}` on the surface id: the host closed the inspector on its own (never for inspector.close,
// tab.destroy or quit). crashed: the inspected page's renderer; inspectorCrashed: the frontend's; disconnected: the
// frontend's WebSocket ended (its secret was accepted once, so it cannot reconnect). A killed frontend renderer is
// reported as whichever of inspectorCrashed / disconnected the host sees first (measured: disconnected). closed: the
// surface's browser closed without the host asking (not seen in CEF 156; a guard). One event per end.
inline constexpr const char* kEventInspectorClosed = "inspector.closed";
inline constexpr const char* kInspectorClosedCrashed = "crashed";
inline constexpr const char* kInspectorClosedInspectorCrashed = "inspectorCrashed";
inline constexpr const char* kInspectorClosedDisconnected = "disconnected";
inline constexpr const char* kInspectorClosedGone = "closed";

std::string InspectorSurfaceId(std::string_view tab);
// The owning tab of a surface id, nullopt for anything else (no suffix, empty tab).
std::optional<std::string> InspectorOwner(std::string_view surface);
// A tab.create id: non-empty, no '#'.
bool IsValidTabId(std::string_view id);

// 32 lowercase hex digits of 16 bytes.
std::string SecretHex(const uint8_t (&bytes)[kInspectorSecretBytes]);
// Equal length and bytes, in time that depends only on the length.
bool ConstantTimeEqual(std::string_view a, std::string_view b);

// The frontend the inspector surface loads.
std::string InspectorFrontendUrl(int port, std::string_view path);

class InspectorSecrets {
 public:
  // Replaces the surface's previous secret. Returns the path (kInspectorPathPrefix + hex).
  std::string Add(const std::string& surface, const uint8_t (&bytes)[kInspectorSecretBytes]);
  // The surface whose path this is (exact match, no query), removed; nullopt for any other path.
  std::optional<std::string> Claim(std::string_view path);
  void Remove(const std::string& surface);
  size_t size() const { return secrets_.size(); }

 private:
  std::map<std::string, std::string> secrets_;  // surface -> 32 hex
};

}  // namespace pbh
