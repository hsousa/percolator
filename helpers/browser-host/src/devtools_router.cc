#include "devtools_router.h"

#include "section_click.h"

#include <array>
#include <charconv>
#include <cstring>

namespace pbh {

namespace {

constexpr int kMaxDepth = 512;

bool IsDigit(char c) { return c >= '0' && c <= '9'; }
bool IsHex(char c) { return IsDigit(c) || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'); }

// Skips JSON values without decoding them (strict enough that a message Chromium would parse differently is refused).
struct Scanner {
  std::string_view s;
  size_t i = 0;

  bool End() const { return i >= s.size(); }
  void Ws() {
    while (!End() && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r')) i++;
  }
  bool Eat(char c) {
    Ws();
    if (End() || s[i] != c) return false;
    i++;
    return true;
  }
  // At a '"': *out = the raw text between the quotes, *escaped = a backslash appeared.
  bool Str(std::string_view* out, bool* escaped) {
    Ws();
    if (End() || s[i] != '"') return false;
    size_t begin = ++i;
    *escaped = false;
    while (!End()) {
      unsigned char c = static_cast<unsigned char>(s[i]);
      if (c == '"') {
        *out = s.substr(begin, i - begin);
        i++;
        return true;
      }
      if (c < 0x20) return false;
      if (c == '\\') {
        *escaped = true;
        if (++i >= s.size()) return false;
        char e = s[i];
        if (e == 'u') {
          for (int k = 1; k <= 4; k++) {
            if (i + static_cast<size_t>(k) >= s.size() || !IsHex(s[i + static_cast<size_t>(k)])) return false;
          }
          i += 4;
        } else if (e != '"' && e != '\\' && e != '/' && e != 'b' && e != 'f' && e != 'n' && e != 'r' && e != 't') {
          return false;
        }
      }
      i++;
    }
    return false;
  }
  bool Number(size_t* begin, size_t* end, bool* integer) {
    Ws();
    *begin = i;
    *integer = true;
    if (!End() && s[i] == '-') i++;
    if (End() || !IsDigit(s[i])) return false;
    if (s[i] == '0') {
      i++;
    } else {
      while (!End() && IsDigit(s[i])) i++;
    }
    if (!End() && s[i] == '.') {
      *integer = false;
      i++;
      if (End() || !IsDigit(s[i])) return false;
      while (!End() && IsDigit(s[i])) i++;
    }
    if (!End() && (s[i] == 'e' || s[i] == 'E')) {
      *integer = false;
      i++;
      if (!End() && (s[i] == '+' || s[i] == '-')) i++;
      if (End() || !IsDigit(s[i])) return false;
      while (!End() && IsDigit(s[i])) i++;
    }
    *end = i;
    return true;
  }
  bool Literal() {
    for (std::string_view lit : {std::string_view("true"), std::string_view("false"), std::string_view("null")}) {
      if (s.substr(i, lit.size()) == lit) {
        i += lit.size();
        return true;
      }
    }
    return false;
  }
  // A string nobody reads (nested keys, values): found by its closing quote with memchr (screencast frames carry
  // megabytes of base64), a quote preceded by an odd run of backslashes being escaped. Contents are not validated.
  bool SkipStr() {
    Ws();
    if (End() || s[i] != '"') return false;
    size_t from = i + 1;
    for (;;) {
      const void* hit = from < s.size() ? memchr(s.data() + from, '"', s.size() - from) : nullptr;
      if (!hit) return false;
      size_t q = static_cast<size_t>(static_cast<const char*>(hit) - s.data());
      size_t slashes = 0;
      while (q - slashes > i + 1 && s[q - slashes - 1] == '\\') slashes++;
      if (slashes % 2 == 0) {
        i = q + 1;
        return true;
      }
      from = q + 1;
    }
  }
  bool Value(int depth) {
    if (depth > kMaxDepth) return false;
    Ws();
    if (End()) return false;
    char c = s[i];
    if (c == '"') return SkipStr();
    if (c == '{' || c == '[') {
      char close = c == '{' ? '}' : ']';
      i++;
      if (Eat(close)) return true;
      for (;;) {
        if (c == '{') {
          if (!SkipStr() || !Eat(':')) return false;
        }
        if (!Value(depth + 1)) return false;
        if (Eat(',')) continue;
        return Eat(close);
      }
    }
    if (c == '-' || IsDigit(c)) {
      size_t b, e;
      bool integer;
      return Number(&b, &e, &integer);
    }
    return Literal();
  }
};

std::string IdText(int64_t id) { return std::to_string(id); }

std::string EmptyReply(int64_t id) { return "{\"id\":" + IdText(id) + ",\"result\":{}}"; }

std::string ErrorReply(int64_t id, int code, const char* message) {
  return "{\"id\":" + IdText(id) + ",\"error\":{\"code\":" + std::to_string(code) + ",\"message\":\"" + message + "\"}}";
}

bool IsReservedInspectorCall(std::string_view m) {
  static constexpr std::array<std::string_view, 19> kReserved = {
      "Page.startScreencast",         "Page.stopScreencast",           "Page.screencastFrameAck",
      "Page.close",                   "Page.setDownloadBehavior",      "Browser.close",
      "Browser.crash",                "Browser.crashGpuProcess",       "Browser.grantPermissions",
      "Browser.resetPermissions",     "Browser.setPermission",         "Browser.setDownloadBehavior",
      "Target.attachToBrowserTarget", "Target.attachToTarget",         "Target.createTarget",
      "Target.closeTarget",           "Target.exposeDevToolsProtocol", "Target.createBrowserContext",
      "Target.disposeBrowserContext"};
  for (std::string_view r : kReserved) {
    if (m == r) return true;
  }
  return false;
}

bool IsHostOnlyEvent(std::string_view m) {
  return m == "Page.screencastFrame" || m == "Page.screencastVisibilityChanged";
}

bool IsHostEnabler(std::string_view m, std::string_view domain) {
  if (m.size() == domain.size() + 7 && m.substr(domain.size()) == ".enable") return true;
  return m == "DOM.getDocument" || m == "DOM.getFlattenedDocument" || m == "Input.setInterceptDrags";
}

bool IsDisable(std::string_view m, std::string_view domain) {
  return m.size() == domain.size() + 8 && m.substr(domain.size()) == ".disable";
}

// Inspector domains the close plan never sends `.disable` for (no such method, state the host side shares, or handled
// apart: Debugger first, Emulation by resets, Target by detach + auto-attach off).
bool NoDisableOnClose(std::string_view d) {
  static constexpr std::array<std::string_view, 12> kSkip = {"Target", "Browser", "Emulation", "Input",  "Storage",
                                                             "IO",     "SystemInfo", "Schema", "Tracing", "DOMDebugger",
                                                             "Memory", "Debugger"};
  for (std::string_view s : kSkip) {
    if (d == s) return true;
  }
  return false;
}

// The call that undoes an Emulation override: (method, params). nullopt: no known reset (left as it is).
std::optional<std::pair<std::string, std::string>> EmulationReset(std::string_view m) {
  struct Row {
    std::string_view set, reset, params;
  };
  static constexpr std::array<Row, 15> kResets = {{
      {"Emulation.setDeviceMetricsOverride", "Emulation.clearDeviceMetricsOverride", "{}"},
      {"Emulation.setTouchEmulationEnabled", "Emulation.setTouchEmulationEnabled", R"({"enabled":false})"},
      {"Emulation.setEmitTouchEventsForMouse", "Emulation.setEmitTouchEventsForMouse", R"({"enabled":false})"},
      {"Emulation.setScriptExecutionDisabled", "Emulation.setScriptExecutionDisabled", R"({"value":false})"},
      {"Emulation.setCPUThrottlingRate", "Emulation.setCPUThrottlingRate", R"({"rate":1})"},
      {"Emulation.setEmulatedMedia", "Emulation.setEmulatedMedia", R"({"media":"","features":[]})"},
      {"Emulation.setEmulatedVisionDeficiency", "Emulation.setEmulatedVisionDeficiency", R"({"type":"none"})"},
      {"Emulation.setGeolocationOverride", "Emulation.clearGeolocationOverride", "{}"},
      {"Emulation.setIdleOverride", "Emulation.clearIdleOverride", "{}"},
      {"Emulation.setFocusEmulationEnabled", "Emulation.setFocusEmulationEnabled", R"({"enabled":false})"},
      {"Emulation.setAutoDarkModeOverride", "Emulation.setAutoDarkModeOverride", "{}"},
      {"Emulation.setTimezoneOverride", "Emulation.setTimezoneOverride", R"({"timezoneId":""})"},
      {"Emulation.setLocaleOverride", "Emulation.setLocaleOverride", "{}"},
      {"Emulation.setUserAgentOverride", "Emulation.setUserAgentOverride", R"({"userAgent":""})"},
      {"Emulation.setDefaultBackgroundColorOverride", "Emulation.setDefaultBackgroundColorOverride", "{}"},
  }};
  for (const Row& r : kResets) {
    if (m == r.set) return std::make_pair(std::string(r.reset), std::string(r.params));
  }
  return std::nullopt;
}

bool IsEmulation(std::string_view m) { return DomainOf(m) == "Emulation"; }

}  // namespace

std::optional<DevToolsFields> ScanDevToolsMessage(std::string_view json) {
  Scanner sc{json};
  DevToolsFields f;
  bool seen_id = false, seen_method = false, seen_session = false;
  if (!sc.Eat('{')) return std::nullopt;
  if (!sc.Eat('}')) {
    for (;;) {
      std::string_view key;
      bool esc;
      if (!sc.Str(&key, &esc) || esc || !sc.Eat(':')) return std::nullopt;
      if (key == "id") {
        if (seen_id) return std::nullopt;
        seen_id = true;
        size_t b, e;
        bool integer;
        if (!sc.Number(&b, &e, &integer) || !integer) return std::nullopt;
        int64_t v = 0;
        auto [p, ec] = std::from_chars(json.data() + b, json.data() + e, v);
        if (ec != std::errc() || p != json.data() + e) return std::nullopt;
        f.has_id = true;
        f.id = v;
        f.id_begin = b;
        f.id_end = e;
      } else if (key == "method" || key == "sessionId") {
        bool& seen = key == "method" ? seen_method : seen_session;
        if (seen) return std::nullopt;
        seen = true;
        std::string_view v;
        bool vesc;
        if (!sc.Str(&v, &vesc) || vesc) return std::nullopt;
        (key == "method" ? f.method : f.session) = std::string(v);
      } else {
        sc.Ws();
        size_t b = sc.i;
        if (!sc.Value(1)) return std::nullopt;
        if (key == "params") {
          f.params_begin = b;
          f.params_end = sc.i;
        }
      }
      if (sc.Eat(',')) continue;
      if (!sc.Eat('}')) return std::nullopt;
      break;
    }
  }
  sc.Ws();
  if (!sc.End()) return std::nullopt;
  return f;
}

std::optional<std::string> ObjectStringField(std::string_view object, std::string_view key) {
  Scanner sc{object};
  if (!sc.Eat('{')) return std::nullopt;
  if (sc.Eat('}')) return std::nullopt;
  for (;;) {
    std::string_view k;
    bool esc;
    if (!sc.Str(&k, &esc) || !sc.Eat(':')) return std::nullopt;
    if (!esc && k == key) {
      sc.Ws();
      std::string_view v;
      bool vesc;
      if (sc.End() || sc.s[sc.i] != '"' || !sc.Str(&v, &vesc) || vesc) return std::nullopt;
      return std::string(v);
    }
    if (!sc.Value(1)) return std::nullopt;
    if (sc.Eat(',')) continue;
    return std::nullopt;
  }
}

std::string ReplaceMessageId(std::string_view json, const DevToolsFields& f, int64_t id) {
  std::string out(json.substr(0, f.id_begin));
  out += IdText(id);
  out += json.substr(f.id_end);
  return out;
}

std::string_view DomainOf(std::string_view method) {
  size_t dot = method.find('.');
  return dot == std::string_view::npos ? std::string_view() : method.substr(0, dot);
}

void DevToolsRouter::OpenInspector() {
  open_ = true;
  inspector_.clear();
  inflight_.clear();
  children_.clear();
  inspector_emulation_.clear();
}

DevToolsRouter::Outbound DevToolsRouter::FromInspector(std::string_view raw, int64_t host_id) {
  std::optional<DevToolsFields> f = ScanDevToolsMessage(raw);
  if (!open_ || !f || !f->has_id || f->method.empty()) {
    stats_.dropped++;
    return {Outbound::Kind::Drop, ""};
  }
  if (IsReservedInspectorCall(f->method)) {
    stats_.refused++;
    return {Outbound::Kind::Reply, ErrorReply(f->id, -32601, "reserved by the host")};
  }
  if (inflight_.size() >= kMaxInflight) {
    stats_.refused++;
    return {Outbound::Kind::Reply, ErrorReply(f->id, -32000, "too many calls in flight")};
  }
  std::string domain(DomainOf(f->method));
  if (f->session.empty() && !domain.empty()) {
    if (IsDisable(f->method, domain)) {
      inspector_.erase(domain);
      if (host_.count(domain)) {
        stats_.swallowed++;
        return {Outbound::Kind::Reply, EmptyReply(f->id)};
      }
    } else {
      inspector_.insert(domain);
      if (IsEmulation(f->method)) inspector_emulation_.insert(f->method);
    }
  }
  inflight_[host_id] = Call{f->id, domain};
  stats_.from_inspector++;
  return {Outbound::Kind::Send, ReplaceMessageId(raw, *f, host_id)};
}

std::optional<std::string> DevToolsRouter::InspectorSendFailed(int64_t host_id) {
  auto it = inflight_.find(host_id);
  if (it == inflight_.end()) return std::nullopt;
  int64_t frontend = it->second.frontend_id;
  inflight_.erase(it);
  return ErrorReply(frontend, -32000, "not sent");
}

bool DevToolsRouter::WouldSwallowHost(std::string_view method) const {
  std::string_view domain = DomainOf(method);
  return !domain.empty() && IsDisable(method, domain) && open_ && inspector_.count(std::string(domain)) > 0;
}

void DevToolsRouter::HostSent(std::string_view method, std::string_view params) {
  std::string domain(DomainOf(method));
  if (domain.empty()) return;
  if (IsDisable(method, domain)) {
    host_.erase(domain);
    return;
  }
  if (IsHostEnabler(method, domain)) host_.insert(domain);
  if (IsEmulation(method)) host_emulation_[std::string(method)] = std::string(params.empty() ? "{}" : params);
}

void DevToolsRouter::HostSwallowed(std::string_view method) {
  host_.erase(std::string(DomainOf(method)));
  stats_.swallowed++;
}

bool DevToolsRouter::FromHost(std::string_view method, std::string_view params) {
  if (WouldSwallowHost(method)) {
    HostSwallowed(method);
    return false;
  }
  HostSent(method, params);
  return true;
}

DevToolsRouter::Inbound DevToolsRouter::FromPage(std::string_view raw) {
  std::optional<DevToolsFields> f = ScanDevToolsMessage(raw);
  if (!f) {
    stats_.dropped++;
    return {};
  }
  if (f->has_id) {
    auto it = inflight_.find(f->id);
    if (it == inflight_.end()) return {true, std::nullopt};
    Call call = it->second;
    inflight_.erase(it);
    stats_.to_inspector++;
    stats_.inspector_domains[call.domain]++;
    return {false, ReplaceMessageId(raw, *f, call.frontend_id)};
  }
  if (f->method.empty()) {
    stats_.dropped++;
    return {};
  }
  // Child sessions the inspector attached (auto-attach, any depth): detached again on close.
  if (open_ && (f->method == "Target.attachedToTarget" || f->method == "Target.detachedFromTarget") &&
      f->params_end > f->params_begin) {
    std::optional<std::string> child =
        ObjectStringField(raw.substr(f->params_begin, f->params_end - f->params_begin), "sessionId");
    if (child) {
      if (f->method == "Target.attachedToTarget") children_.insert(*child);
      else children_.erase(*child);
    }
  }
  std::string domain(DomainOf(f->method));
  if (!f->session.empty()) {
    if (!open_) {
      stats_.dropped++;
      return {};
    }
    stats_.to_inspector++;
    stats_.inspector_domains[domain]++;
    return {false, std::string(raw)};
  }
  if (IsHostOnlyEvent(f->method)) return {true, std::nullopt};
  if (f->method == "Runtime.bindingCalled" && f->params_end > f->params_begin &&
      ObjectStringField(raw.substr(f->params_begin, f->params_end - f->params_begin), "name") == kSectionBinding) {
    return {true, std::nullopt};  // #1707; the frontend may have bindings of its own
  }
  bool host = host_.count(domain) > 0;
  bool inspector = open_ && inspector_.count(domain) > 0;
  if (!host && !inspector) {
    stats_.dropped++;
    return {};
  }
  Inbound in{host, std::nullopt};
  if (inspector) {
    stats_.to_inspector++;
    stats_.inspector_domains[domain]++;
    in.to_inspector = std::string(raw);
  }
  return in;
}

std::vector<std::pair<std::string, std::string>> DevToolsRouter::CloseInspector() {
  if (!open_) return {};
  std::set<std::string> mine, children, emulation;
  mine.swap(inspector_);
  children.swap(children_);
  emulation.swap(inspector_emulation_);
  inflight_.clear();
  open_ = false;
  std::vector<std::pair<std::string, std::string>> plan;
  if (mine.count("Debugger") && !host_.count("Debugger")) plan.emplace_back("Debugger.disable", "{}");
  for (const std::string& c : children) plan.emplace_back("Target.detachFromTarget", "{\"sessionId\":\"" + c + "\"}");
  for (const std::string& d : mine) {
    if (NoDisableOnClose(d) || host_.count(d)) continue;
    plan.emplace_back(d + ".disable", "{}");
  }
  for (const std::string& m : emulation) {
    auto host = host_emulation_.find(m);
    if (host != host_emulation_.end()) {
      plan.emplace_back(m, host->second);  // the host side's own override again (e.g. the person's appearance)
    } else if (std::optional<std::pair<std::string, std::string>> reset = EmulationReset(m)) {
      plan.push_back(*reset);
    }
  }
  if (mine.count("Target")) {
    plan.emplace_back("Target.setAutoAttach", R"({"autoAttach":false,"waitForDebuggerOnStart":false,"flatten":true})");
    plan.emplace_back("Target.setDiscoverTargets", R"({"discover":false})");
  }
  return plan;
}

}  // namespace pbh
