#include "args.h"

#include <errno.h>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <utility>

#include "log.h"

namespace pbh {

bool ParseArgs(int argc, const char* const argv[], HostArgs* out) {
  std::string token_fd;
  std::string native_timeout;
  bool timeout_given = false;
  for (int i = 1; i < argc; i++) {
    std::string a = argv[i];
    std::string* dest = nullptr;
    std::string value;
    for (auto [name, field] : {std::pair{"--socket", &out->socket}, std::pair{"--profile", &out->profile},
                               std::pair{"--token-fd", &token_fd}, std::pair{"--native-timeout", &native_timeout}}) {
      std::string n = name;
      if (a == n && i + 1 < argc) {
        dest = field;
        value = argv[++i];
      } else if (a.rfind(n + "=", 0) == 0) {
        dest = field;
        value = a.substr(n.size() + 1);
      }
    }
    if (dest) {
      if (dest == &native_timeout) timeout_given = true;
      *dest = value;
    } else {
      Log("ignoring argument %s", a.c_str());
    }
  }
  // Plain decimal, at most 9 digits (fits an int).
  if (token_fd.empty() || token_fd.size() > 9) return false;
  int fd = 0;
  for (char c : token_fd) {
    if (c < '0' || c > '9') return false;
    fd = fd * 10 + (c - '0');
  }
  if (fd < 3) return false;  // never stdin/stdout/stderr
  if (timeout_given) {
    // 1...60, plain decimal, no leading zero.
    if (native_timeout.empty() || native_timeout.size() > 2 || native_timeout[0] == '0') return false;
    int seconds = 0;
    for (char c : native_timeout) {
      if (c < '0' || c > '9') return false;
      seconds = seconds * 10 + (c - '0');
    }
    if (seconds > 60) return false;
    out->native_timeout = seconds;
  }
  out->token_fd = fd;
  return !out->socket.empty() && !out->profile.empty() && out->profile[0] == '/';
}

std::optional<std::string> ReadToken(int fd) {
  if (fd < 0) return std::nullopt;
  constexpr size_t kMaxRead = 128;
  constexpr size_t kTokenLength = 64;
  std::string got;
  char buf[kMaxRead];
  bool failed = false;
  while (got.size() < kMaxRead && got.find('\n') == std::string::npos) {
    ssize_t n = read(fd, buf, kMaxRead - got.size());
    if (n < 0 && errno == EINTR) continue;
    if (n < 0) failed = true;
    if (n <= 0) break;
    got.append(buf, static_cast<size_t>(n));
  }
  close(fd);
  if (failed) return std::nullopt;
  if (got.size() == kTokenLength + 1 && got.back() == '\n') got.pop_back();
  if (got.size() != kTokenLength) return std::nullopt;
  for (char c : got) {
    if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return std::nullopt;
  }
  return got;
}

bool SocketDirIsOurs(const std::string& socket_path, std::string* error) {
  size_t slash = socket_path.rfind('/');
  if (socket_path.empty() || socket_path[0] != '/' || slash == std::string::npos) {
    *error = "socket path must be absolute: " + socket_path;
    return false;
  }
  std::string dir = slash == 0 ? "/" : socket_path.substr(0, slash);
  struct stat st{};
  if (lstat(dir.c_str(), &st) != 0) {
    *error = "run dir " + dir + ": " + strerror(errno);
    return false;
  }
  if (!S_ISDIR(st.st_mode) || st.st_uid != geteuid() || (st.st_mode & 0777) != 0700) {
    *error = "run dir " + dir + " must be a directory owned by us with mode 0700 (not a link)";
    return false;
  }
  return true;
}

LockResult LockInstance(const std::string& socket_path, int* fd, std::string* error) {
  *fd = -1;
  std::string path = socket_path + ".lock";
  int lfd = open(path.c_str(), O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
  if (lfd < 0) {
    *error = "lock " + path + ": " + strerror(errno);
    return LockResult::Error;
  }
  struct stat st{};
  if (fstat(lfd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_uid != geteuid()) {
    *error = "lock " + path + " must be a regular file owned by us";
    close(lfd);
    return LockResult::Error;
  }
  if (flock(lfd, LOCK_EX | LOCK_NB) != 0) {
    int e = errno;
    close(lfd);
    if (e == EWOULDBLOCK) {
      *error = "another host holds " + path;
      return LockResult::Held;
    }
    *error = "flock " + path + ": " + strerror(e);
    return LockResult::Error;
  }
  *fd = lfd;
  return LockResult::Locked;
}

bool PrepareProfile(const std::string& path) {
  struct stat st{};
  if (lstat(path.c_str(), &st) != 0) {
    if (errno != ENOENT || mkdir(path.c_str(), 0700) != 0 || lstat(path.c_str(), &st) != 0) {
      Log("profile %s: %s", path.c_str(), strerror(errno));
      return false;
    }
  }
  if (!S_ISDIR(st.st_mode) || st.st_uid != geteuid() || (st.st_mode & 077) != 0) {
    Log("profile %s must be a directory owned by us, closed to group/others (not a link)", path.c_str());
    return false;
  }
  return true;
}

bool NumArg(const ArgMap& args, const char* key, double* out, bool* present) {
  auto it = args.find(key);
  *present = it != args.end();
  if (!*present) return true;
  const std::string& v = it->second;
  if (v.empty() || v.size() > 64) return false;
  // Decimal text only: strtod would also take leading spaces, hex and inf/nan.
  for (char c : v) {
    if (!(std::strchr("0123456789+-.eE", c) && c != '\0')) return false;
  }
  char* end = nullptr;
  double d = std::strtod(v.c_str(), &end);
  if (end != v.c_str() + v.size() || !std::isfinite(d)) return false;
  *out = d;
  return true;
}

bool OriginArg(const ArgMap& args, Origin fallback, Origin* out) {
  auto it = args.find("origin");
  if (it == args.end()) {
    *out = fallback;
    return true;
  }
  if (it->second == "agent") {
    *out = Origin::Agent;
  } else if (it->second == "person") {
    *out = Origin::Person;
  } else {
    return false;
  }
  return true;
}

namespace {
bool InRange(double v, double lo, double hi) { return v >= lo && v <= hi; }
}  // namespace

std::optional<TabSize> CreateSizeArgs(const ArgMap& args) {
  TabSize s{kDefaultTabW, kDefaultTabH};
  bool hw, hh;
  if (!NumArg(args, "w", &s.w, &hw) || !NumArg(args, "h", &s.h, &hh) || !InRange(s.w, 1, kMaxTabSide) ||
      !InRange(s.h, 1, kMaxTabSide)) {
    return std::nullopt;
  }
  return s;
}

std::optional<GeometryArgs> GeometryArgsFrom(const ArgMap& args, double default_scale) {
  GeometryArgs g{0, 0, default_scale, false, 0, 0, false, 0};
  bool hw, hh, hs, hy;
  if (!NumArg(args, "w", &g.w, &hw) || !NumArg(args, "h", &g.h, &hh) || !NumArg(args, "scale", &g.scale, &hs) ||
      !NumArg(args, "x", &g.x, &g.has_origin) || !NumArg(args, "y", &g.y, &hy) ||
      !NumArg(args, "below", &g.below, &g.has_below) || !hw || !hh || !InRange(g.w, 1, kMaxTabSide) ||
      !InRange(g.h, 1, kMaxTabSide) || !InRange(g.scale, 1, kMaxBackingScale) || g.has_origin != hy ||
      std::fabs(g.x) > kMaxScreenCoord || std::fabs(g.y) > kMaxScreenCoord) {
    return std::nullopt;
  }
  return g;
}

std::optional<double> ZoomArg(const ArgMap& args) {
  double level = 0;
  bool has;
  if (!NumArg(args, "level", &level, &has) || !has || std::fabs(level) > kMaxZoomLevel) return std::nullopt;
  return level;
}

std::optional<CastArgs> CastArgsFrom(const ArgMap& args, double default_bitrate) {
  CastArgs c{kMaxCastSide, kMaxCastSide, 85, default_bitrate};
  bool p1, p2, p3, p4;
  if (!NumArg(args, "maxw", &c.maxw, &p1) || !NumArg(args, "maxh", &c.maxh, &p2) ||
      !NumArg(args, "quality", &c.quality, &p3) || !NumArg(args, "bitrate", &c.bitrate, &p4) ||
      !InRange(c.maxw, 1, kMaxCastSide) || !InRange(c.maxh, 1, kMaxCastSide) || !InRange(c.quality, 1, 100) ||
      !InRange(c.bitrate, kMinCastBitrate, kMaxCastBitrate)) {
    return std::nullopt;
  }
  if (c.maxw * c.maxh > kMaxCastArea) {
    double k = std::sqrt(kMaxCastArea / (c.maxw * c.maxh));
    c.maxw = std::max(2.0, static_cast<double>(static_cast<int>(c.maxw * k) & ~1));
    c.maxh = std::max(2.0, static_cast<double>(static_cast<int>(c.maxh * k) & ~1));
  }
  return c;
}

std::optional<std::string> AppearanceScheme(const ArgMap& args) {
  if (args.size() != 1) return std::nullopt;
  auto it = args.find("scheme");
  if (it == args.end()) return std::nullopt;
  if (it->second != "light" && it->second != "dark" && !it->second.empty()) return std::nullopt;
  return it->second;
}

}  // namespace pbh
