#include "args.h"

#include <errno.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cmath>
#include <cstdlib>
#include <cstring>
#include <utility>

#include "log.h"

namespace pbh {

bool ParseArgs(int argc, const char* const argv[], HostArgs* out) {
  for (int i = 1; i < argc; i++) {
    std::string a = argv[i];
    std::string* dest = nullptr;
    std::string value;
    for (auto [name, field] : {std::pair{"--socket", &out->socket}, std::pair{"--profile", &out->profile}}) {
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
      *dest = value;
    } else {
      Log("ignoring argument %s", a.c_str());
    }
  }
  return !out->socket.empty() && !out->profile.empty() && out->profile[0] == '/';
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

}  // namespace pbh
