#include "protocol.h"

#include <cstdint>
#include <optional>
#include <set>
#include <string_view>

#include "utf8.h"

namespace pbh {
namespace {

constexpr int kMaxDepth = 64;

void AppendUtf8(std::string& out, uint32_t cp) {
  if (cp < 0x80) {
    out.push_back(static_cast<char>(cp));
  } else if (cp < 0x800) {
    out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
    out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
  } else if (cp < 0x10000) {
    out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
    out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
    out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
  } else {
    out.push_back(static_cast<char>(0xF0 | (cp >> 18)));
    out.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
    out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
    out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
  }
}

// Strict RFC 8259 reader over one line.
class Reader {
 public:
  explicit Reader(std::string_view s) : s_(s) {}

  bool AtEnd() {
    SkipSpace();
    return p_ == s_.size();
  }

  bool Consume(char c) {
    SkipSpace();
    if (p_ < s_.size() && s_[p_] == c) {
      ++p_;
      return true;
    }
    return false;
  }

  bool PeekIs(char c) {
    SkipSpace();
    return p_ < s_.size() && s_[p_] == c;
  }

  bool String(std::string* out) {
    SkipSpace();
    if (p_ >= s_.size() || s_[p_] != '"') return false;
    ++p_;
    out->clear();
    while (p_ < s_.size()) {
      char c = s_[p_];
      if (c == '"') {
        ++p_;
        return true;
      }
      if (c == '\\') {
        if (!Escape(out)) return false;
        continue;
      }
      if (static_cast<unsigned char>(c) < 0x20) return false;
      size_t start = p_;
      uint32_t cp = 0;
      if (!utf8::Next(s_, p_, cp)) return false;
      out->append(s_.substr(start, p_ - start));
    }
    return false;
  }

  // Integer in int64 range (Swift Int): -?(0|[1-9][0-9]*), no fraction or exponent.
  bool Int(int64_t* out) {
    SkipSpace();
    bool negative = p_ < s_.size() && s_[p_] == '-';
    if (negative) ++p_;
    if (p_ >= s_.size() || !IsDigit(s_[p_])) return false;
    if (s_[p_] == '0' && p_ + 1 < s_.size() && IsDigit(s_[p_ + 1])) return false;
    constexpr uint64_t kMagnitudeMax = uint64_t{INT64_MAX} + 1;  // |INT64_MIN|
    uint64_t magnitude = 0;
    while (p_ < s_.size() && IsDigit(s_[p_])) {
      auto digit = static_cast<uint64_t>(s_[p_] - '0');
      if (magnitude > (kMagnitudeMax - digit) / 10) return false;
      magnitude = magnitude * 10 + digit;
      ++p_;
    }
    if (p_ < s_.size() && (s_[p_] == '.' || s_[p_] == 'e' || s_[p_] == 'E')) return false;
    if (!negative && magnitude > uint64_t{INT64_MAX}) return false;
    *out = negative ? (magnitude == kMagnitudeMax ? INT64_MIN : -static_cast<int64_t>(magnitude))
                    : static_cast<int64_t>(magnitude);
    return true;
  }

  bool Literal(std::string_view word) {
    SkipSpace();
    if (s_.substr(p_, word.size()) != word) return false;
    p_ += word.size();
    return true;
  }

  // Any JSON value, validated and discarded.
  bool SkipValue(int depth) {
    if (depth > kMaxDepth) return false;
    SkipSpace();
    if (p_ >= s_.size()) return false;
    char c = s_[p_];
    if (c == '"') {
      std::string ignored;
      return String(&ignored);
    }
    if (c == '{') {
      ++p_;
      if (Consume('}')) return true;
      do {
        std::string key;
        if (!String(&key) || !Consume(':') || !SkipValue(depth + 1)) return false;
      } while (Consume(','));
      return Consume('}');
    }
    if (c == '[') {
      ++p_;
      if (Consume(']')) return true;
      do {
        if (!SkipValue(depth + 1)) return false;
      } while (Consume(','));
      return Consume(']');
    }
    if (c == 't') return Literal("true");
    if (c == 'f') return Literal("false");
    if (c == 'n') return Literal("null");
    return Number();
  }

 private:
  static bool IsDigit(char c) { return c >= '0' && c <= '9'; }

  static int Hex(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
  }

  void SkipSpace() {
    while (p_ < s_.size() && (s_[p_] == ' ' || s_[p_] == '\t' || s_[p_] == '\n' || s_[p_] == '\r')) ++p_;
  }

  bool Hex4(uint32_t* out) {
    if (p_ + 4 > s_.size()) return false;
    uint32_t value = 0;
    for (size_t k = 0; k < 4; ++k) {
      int digit = Hex(s_[p_ + k]);
      if (digit < 0) return false;
      value = value * 16 + static_cast<uint32_t>(digit);
    }
    p_ += 4;
    *out = value;
    return true;
  }

  bool Escape(std::string* out) {
    ++p_;  // backslash
    if (p_ >= s_.size()) return false;
    char c = s_[p_++];
    switch (c) {
      case '"': out->push_back('"'); return true;
      case '\\': out->push_back('\\'); return true;
      case '/': out->push_back('/'); return true;
      case 'b': out->push_back('\b'); return true;
      case 'f': out->push_back('\f'); return true;
      case 'n': out->push_back('\n'); return true;
      case 'r': out->push_back('\r'); return true;
      case 't': out->push_back('\t'); return true;
      case 'u': break;
      default: return false;
    }
    uint32_t cp = 0;
    if (!Hex4(&cp)) return false;
    if (cp >= 0xDC00 && cp <= 0xDFFF) return false;  // lone low surrogate
    if (cp >= 0xD800 && cp <= 0xDBFF) {
      uint32_t low = 0;
      if (p_ + 2 > s_.size() || s_[p_] != '\\' || s_[p_ + 1] != 'u') return false;
      p_ += 2;
      if (!Hex4(&low) || low < 0xDC00 || low > 0xDFFF) return false;
      cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00);
    }
    AppendUtf8(*out, cp);
    return true;
  }

  bool Digits() {
    size_t start = p_;
    while (p_ < s_.size() && IsDigit(s_[p_])) ++p_;
    return p_ > start;
  }

  bool Number() {
    if (p_ < s_.size() && s_[p_] == '-') ++p_;
    if (p_ >= s_.size() || !IsDigit(s_[p_])) return false;
    if (s_[p_] == '0') {
      ++p_;
      if (p_ < s_.size() && IsDigit(s_[p_])) return false;
    } else {
      Digits();
    }
    if (p_ < s_.size() && s_[p_] == '.') {
      ++p_;
      if (!Digits()) return false;
    }
    if (p_ < s_.size() && (s_[p_] == 'e' || s_[p_] == 'E')) {
      ++p_;
      if (p_ < s_.size() && (s_[p_] == '+' || s_[p_] == '-')) ++p_;
      if (!Digits()) return false;
    }
    return true;
  }

  std::string_view s_;
  size_t p_ = 0;
};

bool ParseStringMap(Reader& reader, std::map<std::string, std::string>* out) {
  if (!reader.Consume('{')) return false;
  out->clear();
  if (reader.Consume('}')) return true;
  do {
    std::string key, value;
    if (!reader.String(&key) || !reader.Consume(':') || !reader.String(&value)) return false;
    if (!out->emplace(std::move(key), std::move(value)).second) return false;  // duplicate key
  } while (reader.Consume(','));
  return reader.Consume('}');
}

void AppendString(std::string& out, std::string_view s) {
  static constexpr char kHex[] = "0123456789abcdef";
  out.push_back('"');
  size_t i = 0;
  while (i < s.size()) {
    size_t start = i;
    uint32_t cp = 0;
    if (!utf8::Next(s, i, cp)) {
      out.append("\xEF\xBF\xBD");
      continue;
    }
    switch (cp) {
      case '"': out.append("\\\""); continue;
      case '\\': out.append("\\\\"); continue;
      case '\b': out.append("\\b"); continue;
      case '\f': out.append("\\f"); continue;
      case '\n': out.append("\\n"); continue;
      case '\r': out.append("\\r"); continue;
      case '\t': out.append("\\t"); continue;
      case 0x2028: out.append("\\u2028"); continue;
      case 0x2029: out.append("\\u2029"); continue;
      default: break;
    }
    if (cp < 0x20 || cp == 0x7F) {
      out.append("\\u00");
      out.push_back(kHex[cp >> 4]);
      out.push_back(kHex[cp & 0xF]);
      continue;
    }
    out.append(s.substr(start, i - start));
  }
  out.push_back('"');
}

void AppendObject(std::string& out, const std::map<std::string, std::string>& map) {
  out.push_back('{');
  bool first = true;
  for (const auto& [key, value] : map) {
    if (!first) out.push_back(',');
    first = false;
    AppendString(out, key);
    out.push_back(':');
    AppendString(out, value);
  }
  out.push_back('}');
}

// Size limits that depend on the op (known only after the whole line is read).
bool WithinLimits(const Request& request, size_t lineSize) {
  const bool cdp = request.op == "cdp";
  if (!cdp && lineSize > kMaxNonCdpLine) return false;
  if (request.args.size() > kMaxArgKeys) return false;
  for (const auto& [key, value] : request.args) {
    if (key.size() > kMaxArgKeyLength) return false;
    size_t limit = kMaxArgValue;
    if (key == "calls") limit = kMaxCallsValue;
    if (cdp && key == "m") limit = kMaxLine;
    if (value.size() > limit) return false;
  }
  return true;
}

}  // namespace

bool ParseRequest(const std::string& line, Request* out) {
  std::string_view s(line);
  if (!s.empty() && s.back() == '\n') {
    s.remove_suffix(1);
    if (!s.empty() && s.back() == '\r') s.remove_suffix(1);
  }
  if (s.size() > kMaxLine || s.find('\n') != std::string_view::npos) return false;
  Reader reader(s);
  if (!reader.Consume('{')) return false;
  Request request;
  std::set<std::string> seen;
  bool haveId = false, haveOp = false;
  if (!reader.Consume('}')) {
    do {
      std::string key;
      if (!reader.String(&key) || !reader.Consume(':')) return false;
      if (!seen.insert(key).second) return false;  // duplicate key
      if (key == "id") {
        if (!reader.Int(&request.id)) return false;
        haveId = true;
      } else if (key == "op") {
        if (!reader.String(&request.op)) return false;
        haveOp = true;
      } else if (key == "tab") {
        if (reader.PeekIs('n')) {
          if (!reader.Literal("null")) return false;
        } else if (!reader.String(&request.tab)) {
          return false;
        }
      } else if (key == "args") {
        if (!ParseStringMap(reader, &request.args)) return false;
      } else if (!reader.SkipValue(2)) {
        return false;
      }
    } while (reader.Consume(','));
    if (!reader.Consume('}')) return false;
  }
  if (!reader.AtEnd() || !haveId || !haveOp || request.op.empty()) return false;
  if (!WithinLimits(request, s.size())) return false;
  *out = std::move(request);
  return true;
}

std::optional<std::string> ParseAuth(const std::string& line) {
  Request request;
  if (!ParseRequest(line, &request) || request.op != "auth" || request.args.size() != 1) return std::nullopt;
  auto it = request.args.find("token");
  if (it == request.args.end() || it->second.size() != 64) return std::nullopt;
  for (char c : it->second) {
    if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return std::nullopt;
  }
  return std::move(it->second);
}

bool PeekRequestId(const std::string& line, int64_t* id) {
  std::string_view s(line);
  if (!s.empty() && s.back() == '\n') {
    s.remove_suffix(1);
    if (!s.empty() && s.back() == '\r') s.remove_suffix(1);
  }
  if (s.size() > kMaxLine || s.find('\n') != std::string_view::npos) return false;
  Reader reader(s);
  if (!reader.Consume('{') || reader.Consume('}')) return false;
  bool found = false;
  std::set<std::string> seen;
  do {
    std::string key;
    if (!reader.String(&key) || !reader.Consume(':')) return found;
    if (!seen.insert(key).second) return key == "id" ? false : found;
    if (key == "id") {
      if (!reader.Int(id)) return false;
      found = true;
    } else if (!reader.SkipValue(2)) {
      return found;
    }
  } while (reader.Consume(','));
  return found;
}

std::string FormatReply(int64_t id, bool ok, const std::string& code, const std::string& message,
                        const std::map<std::string, std::string>& result) {
  std::string out = "{\"id\":" + std::to_string(id) + ",\"ok\":" + (ok ? "true" : "false");
  if (!code.empty()) {
    out.append(",\"code\":");
    AppendString(out, code);
  }
  if (!message.empty()) {
    out.append(",\"message\":");
    AppendString(out, message);
  }
  if (!result.empty()) {
    out.append(",\"result\":");
    AppendObject(out, result);
  }
  out.push_back('}');
  return out;
}

std::string FormatEvent(const std::string& event, const std::string& tab,
                        const std::map<std::string, std::string>& data) {
  std::string out = "{\"event\":";
  AppendString(out, event);
  if (!tab.empty()) {
    out.append(",\"tab\":");
    AppendString(out, tab);
  }
  out.append(",\"data\":");
  AppendObject(out, data);
  out.push_back('}');
  return out;
}

std::string JsonQuote(std::string_view s) {
  std::string out;
  AppendString(out, s);
  return out;
}

bool ParseStringArray(const std::string& json, size_t max_items, size_t max_item_bytes, std::vector<std::string>* out) {
  if (json.size() > kMaxLine) return false;
  Reader reader(json);
  std::vector<std::string> items;
  if (!reader.Consume('[')) return false;
  if (!reader.Consume(']')) {
    do {
      std::string s;
      if (items.size() >= max_items || !reader.String(&s) || s.size() > max_item_bytes) return false;
      items.push_back(std::move(s));
    } while (reader.Consume(','));
    if (!reader.Consume(']')) return false;
  }
  if (!reader.AtEnd()) return false;
  *out = std::move(items);
  return true;
}

bool ParseStringObject(const std::string& json, std::map<std::string, std::string>* out) {
  if (json.size() > kMaxLine) return false;
  Reader reader(json);
  return ParseStringMap(reader, out) && reader.AtEnd();
}

}  // namespace pbh
