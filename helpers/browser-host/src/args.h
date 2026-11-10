// Command line and op-argument parsing (#322). Pure C++ (POSIX for the profile dir): unit tested by tests/units_tests.cc.
#pragma once

#include <map>
#include <optional>
#include <string>

#include "policy.h"

namespace pbh {

using ArgMap = std::map<std::string, std::string>;

// Process exit codes the daemon maps (spec #341): bad arguments or startup token, another host holds the lock.
inline constexpr int kExitUsage = 64;   // EX_USAGE
inline constexpr int kExitLocked = 75;  // EX_TEMPFAIL

struct HostArgs {
  std::string socket, profile;
  int token_fd = -1;
  // #344 test seam: seconds an unanswered native UI request lives (1...60).
  int native_timeout = 60;
};

// `--socket <path> --profile <abs dir> --token-fd <n> [--native-timeout <1...60>]` (also `--x=v`); anything else is logged and ignored (Chromium
// switches pass through). false (exit kExitUsage) when one is missing, the profile is not absolute or the fd is not a
// plain decimal number >= 3. There is no unauthenticated mode.
bool ParseArgs(int argc, const char* const argv[], HostArgs* out);

// The startup token on `fd` (the daemon writes 64 lowercase hex + "\n" and closes its end before spawning us): blocking
// reads of at most 128 bytes in all, until a newline or EOF. Exactly 64 lowercase hex digits, optionally followed by
// one "\n" and nothing else. Always closes fd (CEF helper processes must never inherit it). nullopt on any violation.
std::optional<std::string> ReadToken(int fd);

// The socket path must be absolute and its parent a real directory (lstat: not a link) owned by us with mode exactly
// 0700. Checked before LockInstance (the lock file lives beside the socket) and again by SocketServer::Bind.
bool SocketDirIsOurs(const std::string& socket_path, std::string* error);

// Single instance: flock(LOCK_EX|LOCK_NB) on `<socket_path>.lock` (O_CREAT|O_NOFOLLOW|O_CLOEXEC, 0600, must be a
// regular file of ours), taken before bind and held for the process lifetime (*fd). The lock file is never unlinked
// (flock on an unlinked inode races). Held = another live process has it (exit kExitLocked); Error = anything else
// (a link, open/flock failure) with *error.
enum class LockResult { Locked, Held, Error };
LockResult LockInstance(const std::string& socket_path, int* fd, std::string* error);

// The profile dir: created 0700 when missing; an existing one must be a real directory of ours, closed to others.
bool PrepareProfile(const std::string& path);

// Absent -> true with *present = false. Present: a finite decimal number (<= 64 chars, whole string), else false.
bool NumArg(const ArgMap& args, const char* key, double* out, bool* present);

// args["origin"]: "agent" | "person"; absent -> fallback; anything else -> false.
bool OriginArg(const ArgMap& args, Origin fallback, Origin* out);

// Tab op ranges (tab.mm; nullopt = invalidRequest). Every number via NumArg.
inline constexpr double kMaxTabSide = 16384;               // points, w/h of tab.create and geometry
inline constexpr double kDefaultTabW = 1000, kDefaultTabH = 700;
inline constexpr double kMaxBackingScale = 4;              // geometry scale 1...4
inline constexpr double kMaxScreenCoord = 1e6;             // geometry |x|, |y|
inline constexpr double kMaxZoomLevel = 10;                // Chromium zoom level
inline constexpr double kMaxCastSide = 4096;               // screencast maxw/maxh 1...4096
inline constexpr double kMaxCastArea = 4096.0 * 2304.0;    // H.264 encoder area
inline constexpr double kMinCastBitrate = 1e5, kMaxCastBitrate = 1e8;

struct TabSize {
  double w, h;
};
// tab.create w/h: each 1...kMaxTabSide, absent = kDefaultTabW x kDefaultTabH.
std::optional<TabSize> CreateSizeArgs(const ArgMap& args);

struct GeometryArgs {
  double w, h, scale;
  bool has_origin;  // x and y (screen points, bottom-left), both or neither, |v| <= kMaxScreenCoord
  double x, y;
  bool has_below;
  double below;  // window number
};
// geometry: w/h required 1...kMaxTabSide; scale 1...kMaxBackingScale (absent = default_scale); x,y together.
std::optional<GeometryArgs> GeometryArgsFrom(const ArgMap& args, double default_scale);

// zoom: level required, |level| <= kMaxZoomLevel.
std::optional<double> ZoomArg(const ArgMap& args);

struct CastArgs {
  double maxw, maxh, quality, bitrate;
};
// screencast{on:true}: maxw/maxh 1...kMaxCastSide (absent 4096), quality 1...100 (absent 85), bitrate
// kMinCastBitrate...kMaxCastBitrate (absent default_bitrate). A budget over kMaxCastArea is scaled into it (aspect
// kept, each side even, >= 2).
std::optional<CastArgs> CastArgsFrom(const ArgMap& args, double default_bitrate);

// `appearance{scheme}` (per-tab light/dark override): args exactly {scheme}, value exactly "light", "dark" or "" (clear =
// system); anything else (other value, extra or missing args, case variants) -> nullopt (invalidRequest).
std::optional<std::string> AppearanceScheme(const ArgMap& args);

}  // namespace pbh
