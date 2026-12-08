#include "launch_switches.h"

namespace pbh {

const std::vector<SwitchRule>& RequiredFlagSwitches() {
  static const std::vector<SwitchRule> rules = {
      // The tab windows are transparent and usually covered: never let Chromium treat them as hidden (also keeps
      // pages running while the screen is locked).
      {"disable-backgrounding-occluded-windows", "tab windows are covered, not hidden"},
      {"disable-renderer-backgrounding", "tab windows are covered, not hidden"},
      {"disable-background-timer-throttling", "tab windows are covered, not hidden"},
      // No Keychain prompt for the cookie encryption key.
      {"use-mock-keychain", "no Keychain prompt for the cookie encryption key"},
      // No web notifications (the macOS notification prompt is stopped in main.mm, before CEF starts).
      {"disable-notifications", "no web notifications"},
      // No local-network traffic (macOS asks "find devices on local networks?" for the first packet, spike #315):
      // Chromium's own DNS client sends UDP to the LAN resolver; background networking and Cast/DIAL discovery
      // (multicast) too. Without AsyncDns lookups go through getaddrinfo (mDNSResponder).
      {"disable-background-networking", "no local-network or background traffic"},
      {"disable-component-update", "no component update traffic"},
  };
  return rules;
}

const std::vector<std::string>& DisabledFeatures() {
  // No internet traffic at startup either (#322 net log, CEF 156): network time (clients2.google.com/time),
  // AI Mode eligibility (www.google.com/async/folae), and one component update check that survives
  // --disable-component-update (update.googleapis.com + edgedl.me.gvt1.com download, appid
  // ceofaddefefcbblgcgnibnonglccbfja): its update URL points at port 0, which Chromium refuses before opening a
  // socket (ERR_UNSAFE_PORT). CEF 158 added a startup preconnect to the search engine (www.google.com).
  static const std::vector<std::string> features = {
      "AsyncDns", "MediaRouter", "DialMediaRouteProvider", "CastMediaRouteProvider", "OptimizationHints",
      "NetworkTimeServiceQuerying", "AimEnabled", "AimServerEligibilityEnabled", "AimServerRequestOnStartupEnabled",
      "AimEligibilityComponentExtension", "PreconnectToSearch"};
  return features;
}

void ApplyLaunchSwitches(SwitchTarget& target) {
  for (const auto& rule : RequiredFlagSwitches()) target.Append(rule.name);
  std::string off;
  for (const auto& f : DisabledFeatures()) {
    if (!off.empty()) off += ",";
    off += f;
  }
  const std::string prev = target.Value("disable-features");
  target.AppendValue("disable-features", prev.empty() ? off : prev + "," + off);
  if (!target.Has(kSwitchComponentUpdater)) target.AppendValue(kSwitchComponentUpdater, kComponentUpdaterValue);
}

const std::vector<std::string>& ForbiddenSwitches() {
  static const std::vector<std::string> names = {
      "no-sandbox",       "disable-gpu-sandbox", "disable-setuid-sandbox", "single-process",
      "in-process-gpu",   "renderer-cmd-prefix", "utility-cmd-prefix",     "gpu-launcher",
      "browser-subprocess-path"};
  return names;
}

std::string FirstForbiddenArg(int argc, const char* const argv[]) {
  for (int i = 1; i < argc; ++i) {
    if (argv[i] == nullptr) continue;
    std::string arg = argv[i];
    if (arg == "--") break;
    if (arg.size() < 2 || arg[0] != '-') continue;
    std::string name = arg.substr(arg[1] == '-' ? 2 : 1);
    name = name.substr(0, name.find('='));
    for (const auto& forbidden : ForbiddenSwitches()) {
      if (name == forbidden) return forbidden;
    }
  }
  return "";
}

std::string FirstForbiddenSwitch(const SwitchTarget& target) {
  for (const auto& forbidden : ForbiddenSwitches()) {
    if (target.Has(forbidden)) return forbidden;
  }
  return "";
}

}  // namespace pbh
