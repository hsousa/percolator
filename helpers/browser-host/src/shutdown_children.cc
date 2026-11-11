#include "shutdown_children.h"

#include <libproc.h>
#include <sys/sysctl.h>
#include <unistd.h>

#include <cstring>

namespace pbh {

namespace {

constexpr int kMaxArgc = 4096;

// The process's KERN_PROCARGS2 buffer, "" when unreadable (gone, not ours).
std::string ProcArgsOf(pid_t pid) {
  int max = 0;
  size_t size = sizeof max;
  int argmax_mib[] = {CTL_KERN, KERN_ARGMAX};
  if (sysctl(argmax_mib, 2, &max, &size, nullptr, 0) != 0 || max <= 0) return "";
  std::string buf(static_cast<size_t>(max), '\0');
  size = buf.size();
  int mib[] = {CTL_KERN, KERN_PROCARGS2, pid};
  if (sysctl(mib, 3, buf.data(), &size, nullptr, 0) != 0) return "";
  buf.resize(size);
  return buf;
}

}  // namespace

std::vector<std::string> ParseProcArgs(const std::string& buf) {
  int argc = 0;
  if (buf.size() < sizeof argc) return {};
  std::memcpy(&argc, buf.data(), sizeof argc);
  if (argc <= 0 || argc > kMaxArgc) return {};
  size_t pos = buf.find('\0', sizeof argc);  // end of the exec path
  if (pos == std::string::npos) return {};
  while (pos < buf.size() && buf[pos] == '\0') ++pos;  // padding (an empty argv[0] would be taken for it)
  std::vector<std::string> argv;
  size_t p = pos;
  while (static_cast<int>(argv.size()) < argc) {
    size_t end = buf.find('\0', p);
    if (end == std::string::npos) return {};
    argv.emplace_back(buf, p, end - p);
    p = end + 1;
  }
  return argv;
}

bool IsNetworkServiceProcess(const std::vector<std::string>& argv) {
  bool utility = false, network = false;
  for (size_t i = 1; i < argv.size(); ++i) {
    if (argv[i] == "--type=utility") utility = true;
    if (argv[i] == kNetworkServiceSubType) network = true;
  }
  return utility && network;
}

std::vector<pid_t> NetworkServiceChildren() {
  std::vector<pid_t> pids(256);
  int bytes = proc_listpids(PROC_PPID_ONLY, static_cast<uint32_t>(getpid()), pids.data(),
                            static_cast<int>(pids.size() * sizeof(pid_t)));
  if (bytes <= 0) return {};
  pids.resize(static_cast<size_t>(bytes) / sizeof(pid_t));
  std::vector<pid_t> found;
  for (pid_t pid : pids) {
    if (pid > 0 && IsNetworkServiceProcess(ParseProcArgs(ProcArgsOf(pid)))) found.push_back(pid);
  }
  return found;
}

}  // namespace pbh
