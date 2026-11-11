// #453: CefShutdown waits (Chromium BrowserProcessIOThread::ProcessHostCleanUp, up to 10 s) for the network service
// process to exit. Under CPU load that process can sit in its ThreadPool shutdown behind a BEST_EFFORT task whose
// background-QoS worker never gets the CPU (measured after an inspector session: runnable, priority 4, 0 CPU time).
// The browser's own ThreadPool shutdown (Preferences, History, Web Data writes) runs only AFTER that wait, so the host
// never leaves through _exit there: main.mm SIGKILLs the network service alone `kNetworkServiceGraceSeconds` after
// leaving the message loop. Only network-service state still queued is lost (HTTP cache index, HSTS/alt-svc/NEL);
// cookies are flushed before the loop is left, site storage lives in the storage service.
// Pure std + POSIX/libproc (no CEF): units_tests.cc spawns real children.
#pragma once

#include <sys/types.h>

#include <string>
#include <vector>

namespace pbh {

inline constexpr double kNetworkServiceGraceSeconds = 1.0;
inline constexpr const char* kNetworkServiceSubType = "--utility-sub-type=network.mojom.NetworkService";

// argv from a KERN_PROCARGS2 buffer (int argc, exec path, NUL padding, argc NUL-terminated strings, env). Empty when
// the buffer is short or malformed (argc <= 0 or > 4096, a string without its NUL). An empty argv[0] reads as padding.
std::vector<std::string> ParseProcArgs(const std::string& buf);
// Chromium's network service: a `--type=utility` process with exactly `kNetworkServiceSubType` (argv[1...]).
bool IsNetworkServiceProcess(const std::vector<std::string>& argv);
// This process's live children whose argv says network service (unreadable ones skipped).
std::vector<pid_t> NetworkServiceChildren();

}  // namespace pbh
