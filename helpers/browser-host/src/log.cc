#include "log.h"

#include <cstdarg>
#include <cstdio>
#include <ctime>

#include <sys/time.h>
#include <unistd.h>

namespace pbh {

void Log(const char* fmt, ...) {
  char body[2048];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(body, sizeof body, fmt, ap);
  va_end(ap);
  timeval tv{};
  gettimeofday(&tv, nullptr);
  tm local{};
  localtime_r(&tv.tv_sec, &local);
  char line[2200];
  int n = snprintf(line, sizeof line, "%02d:%02d:%02d.%03d [browser-host %d] %s\n", local.tm_hour, local.tm_min,
                   local.tm_sec, static_cast<int>(tv.tv_usec / 1000), getpid(), body);
  if (n < 0) return;
  size_t len = static_cast<size_t>(n) < sizeof line ? static_cast<size_t>(n) : sizeof line - 1;
  if (len && line[len - 1] != '\n') line[len - 1] = '\n';  // truncated
  // One write per line: helpers share stderr, lines must not interleave.
  ssize_t ignored = write(STDERR_FILENO, line, len);
  (void)ignored;
}

}  // namespace pbh
