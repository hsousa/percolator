// Chromium command-line switches the host applies at launch (no LAN/internet traffic at startup, no prompts, tabs
// never treated as hidden). Pure: HostApp wraps CefCommandLine in a SwitchTarget; tests use a fake.
#pragma once

#include <string>
#include <vector>

namespace pbh {

struct SwitchRule {
  const char* name;     // switch without leading dashes
  const char* purpose;  // why it is applied
};

inline constexpr const char* kSwitchComponentUpdater = "component-updater";
inline constexpr const char* kComponentUpdaterValue = "url-source=http://127.0.0.1:0/";

// Valueless switches.
const std::vector<SwitchRule>& RequiredFlagSwitches();
// Tokens merged into --disable-features.
const std::vector<std::string>& DisabledFeatures();

class SwitchTarget {
 public:
  virtual ~SwitchTarget() = default;
  virtual bool Has(const std::string& name) const = 0;
  virtual std::string Value(const std::string& name) const = 0;
  virtual void Append(const std::string& name) = 0;
  virtual void AppendValue(const std::string& name, const std::string& value) = 0;
};

void ApplyLaunchSwitches(SwitchTarget& target);

// Switches that turn the helper sandbox off or run web content outside the sandboxed helpers (#343): the host refuses
// to start with any of them (exit kExitUsage), never strips them silently.
const std::vector<std::string>& ForbiddenSwitches();
// The first forbidden switch in argv[1...] (Chromium's POSIX syntax: "--name" or "-name", optionally "=value"; a bare
// "--" ends the switches), or "" when there is none.
std::string FirstForbiddenArg(int argc, const char* const argv[]);
// The first forbidden switch `target` holds (the command line as CEF parsed it), or "".
std::string FirstForbiddenSwitch(const SwitchTarget& target);

}  // namespace pbh
