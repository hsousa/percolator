// Host log: one line per call on stderr (stdout stays empty; the daemon keeps the stderr tail in browser-host.log).
#pragma once

namespace pbh {

void Log(const char* fmt, ...) __attribute__((format(printf, 1, 2)));

}  // namespace pbh
