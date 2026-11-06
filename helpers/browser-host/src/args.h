// Command line and op-argument parsing (#322). Pure C++ (POSIX for the profile dir): unit tested by tests/units_tests.cc.
#pragma once

#include <map>
#include <string>

#include "policy.h"

namespace pbh {

using ArgMap = std::map<std::string, std::string>;

struct HostArgs {
  std::string socket, profile;
};

// `--socket <path> --profile <abs dir>` (also `--x=v`); anything else is logged and ignored (Chromium switches pass
// through). false when either is missing or the profile is not absolute.
bool ParseArgs(int argc, const char* const argv[], HostArgs* out);

// The profile dir: created 0700 when missing; an existing one must be a real directory of ours, closed to others.
bool PrepareProfile(const std::string& path);

// Absent -> true with *present = false. Present: a finite decimal number (<= 64 chars, whole string), else false.
bool NumArg(const ArgMap& args, const char* key, double* out, bool* present);

// args["origin"]: "agent" | "person"; absent -> fallback; anything else -> false.
bool OriginArg(const ArgMap& args, Origin fallback, Origin* out);

}  // namespace pbh
