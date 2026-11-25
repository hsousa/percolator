#include "policy.h"

#include <array>
#include <cstdint>
#include <optional>
#include <string_view>
#include <vector>

#include "utf8.h"

namespace pbh {
namespace {

bool IsDigit(char c) { return c >= '0' && c <= '9'; }
bool IsAlpha(char c) { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'); }
char Lower(char c) { return c >= 'A' && c <= 'Z' ? static_cast<char>(c - 'A' + 'a') : c; }

int HexValue(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  c = Lower(c);
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  return -1;
}

bool EndsWith(std::string_view s, std::string_view suffix) {
  return s.size() >= suffix.size() && s.substr(s.size() - suffix.size()) == suffix;
}

std::vector<std::string_view> Split(std::string_view s, char sep) {
  std::vector<std::string_view> parts;
  size_t start = 0;
  while (true) {
    size_t at = s.find(sep, start);
    if (at == std::string_view::npos) {
      parts.push_back(s.substr(start));
      return parts;
    }
    parts.push_back(s.substr(start, at - start));
    start = at + 1;
  }
}

struct Range {
  uint32_t first, last;
};

template <size_t N>
bool InRanges(uint32_t cp, const std::array<Range, N>& ranges) {
  for (const Range& range : ranges) {
    if (cp >= range.first && cp <= range.last) return true;
  }
  return false;
}

// Tier 1, rejected outright (malformed): code points IDNA (UTS 46: NFKC + case fold + "mapped to nothing") is known
// to turn into ASCII or delete, other than the ones NormalizeHost maps itself. Rejected rather than half-emulating
// NFKC: these carry no letters real domain names need.
bool IsFoldableCompatibility(uint32_t cp) {
  static constexpr std::array<Range, 26> kRanges = {{
      {0x0080, 0x00BF},    // C1 controls, NBSP, soft hyphen, superscript digits, ordinal indicators
      {0x0130, 0x0130},    // I with dot -> "i" + U+0307
      {0x0132, 0x0133},    // IJ ij
      {0x013F, 0x0140},    // L/l with middle dot -> "l" + U+00B7
      {0x0149, 0x0149},    // 'n
      {0x017F, 0x017F},    // long s -> s
      {0x01C4, 0x01CC},    // DZ/Dz/dz with caron, LJ, NJ digraphs
      {0x01F1, 0x01F3},    // DZ digraphs
      {0x1E9A, 0x1E9B},    // a with right half ring, long s with dot
      {0x02B0, 0x02FF},    // modifier letters
      {0x034F, 0x034F},    // combining grapheme joiner (deleted)
      {0x180B, 0x180F},    // Mongolian variation selectors (deleted)
      {0x1D2C, 0x1D7F},    // phonetic modifier letters
      {0x2000, 0x218F},    // punctuation incl. zero-width and one-dot leader, super/subscripts, letterlike, numerals
      {0x2460, 0x24FF},    // enclosed alphanumerics
      {0x3000, 0x303F},    // CJK symbols (U+3002 handled before)
      {0x3200, 0x33FF},    // enclosed CJK letters, CJK compatibility (squared Latin)
      {0xFB00, 0xFB4F},    // alphabetic presentation forms: ff fi fl ffi ffl st, Hebrew wide/plus forms
      {0xFE00, 0xFE1F},    // variation selectors, vertical forms
      {0xFE30, 0xFE6F},    // CJK compatibility / small forms (small full stop)
      {0xFEFF, 0xFEFF},    // BOM / zero-width no-break space (deleted)
      {0xFF00, 0xFFEF},    // halfwidth/fullwidth not mapped before
      {0x1BCA0, 0x1BCA3},  // shorthand format controls (deleted)
      {0x1D400, 0x1D7FF},  // mathematical alphanumerics
      {0x1F100, 0x1F1FF},  // enclosed alphanumeric supplement
      {0xE0000, 0xE0FFF},  // tags, variation selectors supplement (deleted)
  }};
  return InRanges(cp, kRanges);
}

// Tier 2, a superset of tier 1: blocks where UTS 46 *might* yield ASCII or nothing (Latin/Greek/phonetic extensions,
// combining marks, symbols, compatibility and format characters, default ignorables). A string check cannot match
// Chromium's mapping tables exactly, so each such code point is treated as an unknown string (any ASCII incl. dots,
// or nothing) and the host is judged by what that could produce (FoldedTailVerdict). Scripts whose letters never
// fold to ASCII (Cyrillic, CJK, kana, Hangul, Arabic, ...) and Latin-1 letters stay literal.
bool MayFoldToAscii(uint32_t cp) {
  if (cp >= 0x00C0 && cp <= 0x00FF) return cp == 0x00DF;  // Latin-1 letters stay; sharp s -> "ss" (transitional)
  static constexpr std::array<Range, 22> kRanges = {{
      {0x0080, 0x03FF},    // Latin-1 .. Latin Ext-B, IPA, modifiers, combining marks, Greek (U+037E -> ';')
      {0x061C, 0x061C},    // Arabic letter mark (ignorable)
      {0x115F, 0x1160},    // Hangul fillers (ignorable)
      {0x17B4, 0x17B5},    // Khmer inherent vowels (ignorable)
      {0x180B, 0x180F},    // Mongolian variation selectors (ignorable)
      {0x1AB0, 0x1AFF},    // combining diacritical marks extended
      {0x1D00, 0x1FFF},    // phonetic extensions, Latin Ext Additional, Greek Extended (U+1FEF -> '`')
      {0x2000, 0x2BFF},    // punctuation, super/subscripts, letterlike (Kelvin -> k), number forms, enclosed, symbols
      {0x2C60, 0x2C7F},    // Latin Ext-C (U+2C7C -> j)
      {0x2E00, 0x2E7F},    // supplemental punctuation
      {0x3000, 0x303F},    // CJK symbols and punctuation
      {0x3164, 0x3164},    // Hangul filler (ignorable)
      {0x3200, 0x33FF},    // enclosed CJK, CJK compatibility (squared Latin)
      {0xA700, 0xA7FF},    // Latin Ext-D (U+A7F2..A7F4 -> c f q)
      {0xAB30, 0xAB6F},    // Latin Ext-E
      {0xFB00, 0xFB4F},    // alphabetic presentation forms
      {0xFE00, 0xFFFF},    // variation selectors, small/halfwidth/fullwidth forms, specials
      {0x10780, 0x107BF},  // Latin Ext-F (modifier letters)
      {0x1BCA0, 0x1BCA3},  // shorthand format controls
      {0x1D000, 0x1D7FF},  // musical symbols (ignorable formats), mathematical alphanumerics
      {0x1F100, 0x1F2FF},  // enclosed alphanumeric / ideographic supplement
      {0xE0000, 0xE0FFF},  // tags, variation selectors supplement
  }};
  return InRanges(cp, kRanges);
}

struct NormalizedHost {
  std::string host;
  // ASCII-lowercased text after the last MayFoldToAscii code point; nullopt when the host has none.
  std::optional<std::string> foldTail;
};

// Percent-decodes the host, maps fullwidth ASCII and the ideographic/fullwidth/halfwidth full stops the way IDNA does,
// lowercases ASCII. Non-ASCII letters are kept as-is (an IDN; DNS decides). nullopt = malformed.
std::optional<NormalizedHost> NormalizeHost(std::string_view raw) {
  std::string decoded;
  decoded.reserve(raw.size());
  for (size_t i = 0; i < raw.size(); ++i) {
    if (raw[i] != '%') {
      decoded.push_back(raw[i]);
      continue;
    }
    if (i + 2 >= raw.size()) return std::nullopt;
    int hi = HexValue(raw[i + 1]), lo = HexValue(raw[i + 2]);
    if (hi < 0 || lo < 0) return std::nullopt;
    decoded.push_back(static_cast<char>(hi * 16 + lo));
    i += 2;
  }
  NormalizedHost out;
  std::string& host = out.host;
  host.reserve(decoded.size());
  std::optional<size_t> tailStart;
  size_t i = 0;
  while (i < decoded.size()) {
    size_t start = i;
    uint32_t cp = 0;
    if (!utf8::Next(decoded, i, cp)) return std::nullopt;
    if (cp == 0x3002 || cp == 0xFF0E || cp == 0xFF61) {
      host.push_back('.');
    } else if (cp >= 0xFF01 && cp <= 0xFF5E) {
      host.push_back(Lower(static_cast<char>(cp - 0xFF01 + 0x21)));
    } else if (cp >= 0x80) {
      if (IsFoldableCompatibility(cp)) return std::nullopt;
      host.append(decoded, start, i - start);
      if (MayFoldToAscii(cp)) tailStart = host.size();
    } else {
      host.push_back(Lower(static_cast<char>(cp)));
    }
  }
  // WHATWG forbidden domain code points (after decoding and mapping).
  for (char ch : host) {
    auto c = static_cast<unsigned char>(ch);
    if (c <= 0x20 || c == 0x7F) return std::nullopt;
    if (std::string_view("#%/:<>?@[\\]^|").find(ch) != std::string_view::npos) return std::nullopt;
  }
  if (tailStart) out.foldTail = host.substr(*tailStart);
  return out;
}

bool IsHexDigits(std::string_view s) {
  return s.find_first_not_of("0123456789abcdef") == std::string_view::npos;
}

bool IsSuffixOf(std::string_view s, std::string_view whole) { return EndsWith(whole, s); }

// WHATWG "ends in a number": the last label (one trailing dot ignored) is decimal digits or 0x + hex digits.
bool EndsInNumber(std::string_view host) {
  std::vector<std::string_view> parts = Split(host, '.');
  if (parts.back().empty()) {
    if (parts.size() == 1) return false;
    parts.pop_back();
  }
  std::string_view last = parts.back();
  if (!last.empty() && last.find_first_not_of("0123456789") == std::string_view::npos) return true;
  if (last.size() >= 2 && last[0] == '0' && last[1] == 'x') {
    return last.substr(2).find_first_not_of("0123456789abcdef") == std::string_view::npos;
  }
  return false;
}

// WHATWG IPv4 number: decimal, 0x hex, leading-0 octal. Values past 2^32 saturate (always rejected later).
std::optional<uint64_t> ParseIPv4Number(std::string_view part) {
  if (part.empty()) return std::nullopt;
  int radix = 10;
  if (part.size() >= 2 && part[0] == '0' && (part[1] == 'x' || part[1] == 'X')) {
    radix = 16;
    part.remove_prefix(2);
  } else if (part.size() >= 2 && part[0] == '0') {
    radix = 8;
    part.remove_prefix(1);
  }
  uint64_t value = 0;
  for (char c : part) {
    int digit = HexValue(c);
    if (digit < 0 || digit >= radix) return std::nullopt;
    value = value * static_cast<uint64_t>(radix) + static_cast<uint64_t>(digit);
    if (value > 0xFFFFFFFFull) value = 0x100000000ull;
  }
  return value;
}

std::optional<uint32_t> ParseIPv4(std::string_view host) {
  std::vector<std::string_view> parts = Split(host, '.');
  if (parts.back().empty() && parts.size() > 1) parts.pop_back();
  if (parts.size() > 4) return std::nullopt;
  std::vector<uint64_t> numbers;
  for (std::string_view part : parts) {
    std::optional<uint64_t> number = ParseIPv4Number(part);
    if (!number) return std::nullopt;
    numbers.push_back(*number);
  }
  for (size_t k = 0; k + 1 < numbers.size(); ++k) {
    if (numbers[k] > 255) return std::nullopt;
  }
  uint64_t limit = uint64_t{1} << (8 * (5 - numbers.size()));
  if (numbers.back() >= limit) return std::nullopt;
  uint64_t address = numbers.back();
  for (size_t k = 0; k + 1 < numbers.size(); ++k) address += numbers[k] << (8 * (3 - k));
  return static_cast<uint32_t>(address);
}

// WHATWG IPv6 parser (no zone ids; embedded IPv4 only as strict dotted decimal).
std::optional<std::array<uint16_t, 8>> ParseIPv6(std::string_view s) {
  std::array<uint16_t, 8> address{};
  size_t piece = 0;
  std::optional<size_t> compress;
  size_t p = 0;
  const size_t n = s.size();
  if (p < n && s[p] == ':') {
    if (p + 1 >= n || s[p + 1] != ':') return std::nullopt;
    p += 2;
    ++piece;
    compress = piece;
  }
  while (p < n) {
    if (piece == 8) return std::nullopt;
    if (s[p] == ':') {
      if (compress) return std::nullopt;
      ++p;
      ++piece;
      compress = piece;
      continue;
    }
    unsigned value = 0;
    size_t length = 0;
    while (length < 4 && p < n && HexValue(s[p]) >= 0) {
      value = value * 16 + static_cast<unsigned>(HexValue(s[p]));
      ++p;
      ++length;
    }
    if (p < n && s[p] == '.') {
      if (length == 0) return std::nullopt;
      p -= length;
      if (piece > 6) return std::nullopt;
      int seen = 0;
      while (p < n) {
        int v4 = -1;
        if (seen > 0) {
          if (s[p] == '.' && seen < 4) {
            ++p;
          } else {
            return std::nullopt;
          }
        }
        if (p >= n || !IsDigit(s[p])) return std::nullopt;
        while (p < n && IsDigit(s[p])) {
          int digit = s[p] - '0';
          if (v4 == -1) {
            v4 = digit;
          } else if (v4 == 0) {
            return std::nullopt;
          } else {
            v4 = v4 * 10 + digit;
          }
          if (v4 > 255) return std::nullopt;
          ++p;
        }
        address[piece] = static_cast<uint16_t>(address[piece] * 0x100 + v4);
        ++seen;
        if (seen == 2 || seen == 4) ++piece;
      }
      if (seen != 4) return std::nullopt;
      break;
    }
    if (p < n && s[p] == ':') {
      ++p;
      if (p >= n) return std::nullopt;
    } else if (p < n) {
      return std::nullopt;
    }
    address[piece] = static_cast<uint16_t>(value);
    ++piece;
  }
  if (compress) {
    size_t swaps = piece - *compress;
    piece = 7;
    while (piece != 0 && swaps > 0) {
      std::swap(address[piece], address[*compress + swaps - 1]);
      --piece;
      --swaps;
    }
  } else if (piece != 8) {
    return std::nullopt;
  }
  return address;
}

Verdict ClassifyIPv4(uint32_t a) {
  if ((a & 0xFFFF0000u) == 0xA9FE0000u) return Verdict::BlockLinkLocal;     // 169.254/16
  if ((a & 0xFF000000u) == 0x00000000u ||                                     // 0/8 (0.0.0.0)
      (a & 0xFF000000u) == 0x7F000000u ||                                     // 127/8
      (a & 0xFF000000u) == 0x0A000000u ||                                     // 10/8
      (a & 0xFFF00000u) == 0xAC100000u ||                                     // 172.16/12
      (a & 0xFFFF0000u) == 0xC0A80000u ||                                     // 192.168/16
      (a & 0xFFC00000u) == 0x64400000u ||                                     // 100.64/10 CGNAT (tailnets)
      (a & 0xF0000000u) == 0xE0000000u ||                                     // 224/4 multicast
      a == 0xFFFFFFFFu) {                                                     // limited broadcast
    return Verdict::BlockLocalNetwork;
  }
  return Verdict::Allow;
}

constexpr std::string_view kPrivateSuffixes[] = {".localhost", ".local",    ".lan",
                                                 ".home.arpa", ".internal", ".ts.net"};

Verdict ClassifyIPv6(const std::array<uint16_t, 8>& a) {
  if ((a[0] & 0xFFC0) == 0xFE80) return Verdict::BlockLinkLocal;  // fe80::/10
  uint32_t v4 = (uint32_t{a[6]} << 16) | a[7];
  bool zero64 = a[0] == 0 && a[1] == 0 && a[2] == 0 && a[3] == 0;
  // IPv4-mapped ::ffff:0:0/96 and IPv4-compatible ::/96 (incl. :: and ::1).
  if (zero64 && a[4] == 0 && (a[5] == 0xFFFF || a[5] == 0)) return ClassifyIPv4(v4);
  // IPv4-translated ::ffff:0:0:0/96 (SIIT).
  if (zero64 && a[4] == 0xFFFF && a[5] == 0) return ClassifyIPv4(v4);
  // NAT64 well-known prefix 64:ff9b::/96 reaches the embedded IPv4 on a NAT64 network.
  if (a[0] == 0x64 && a[1] == 0xFF9B && a[2] == 0 && a[3] == 0 && a[4] == 0 && a[5] == 0) return ClassifyIPv4(v4);
  if ((a[0] & 0xFE00) == 0xFC00 ||  // fc00::/7 ULA
      (a[0] & 0xFFC0) == 0xFEC0 ||  // fec0::/10 site-local (deprecated, still routable on some LANs)
      (a[0] & 0xFF00) == 0xFF00) {  // ff00::/8 multicast
    return Verdict::BlockLocalNetwork;
  }
  return Verdict::Allow;
}

// Private names by suffix (ADR 0024; Swift twin `PrivateHost`, which also holds the single-label rule).
bool IsLocalName(std::string_view host) {
  if (host == "localhost.localdomain") return true;
  for (std::string_view suffix : kPrivateSuffixes) {
    if (EndsWith(host, suffix)) return true;
  }
  return false;
}

// Name or IPv4 after trailing dots are stripped (Chromium/getaddrinfo treat "127.0.0.1.." as the address).
Verdict ClassifyName(std::string_view host) {
  while (!host.empty() && host.back() == '.') host.remove_suffix(1);
  if (host.empty()) return Verdict::BlockMalformed;
  if (EndsInNumber(host)) {
    std::optional<uint32_t> v4 = ParseIPv4(host);
    return v4 ? ClassifyIPv4(*v4) : Verdict::BlockMalformed;
  }
  return IsLocalName(host) ? Verdict::BlockLocalNetwork : Verdict::Allow;
}

// `tail` follows a code point UTS 46 might expand to any ASCII (dots included) or nothing, so the host may be
// "<anything>" + tail. Malformed if that could end in a number (an IPv4 literal, maybe link-local); local-network if
// it could be a local name; else the fold cannot change the verdict.
Verdict FoldedTailVerdict(std::string_view tail) {
  while (!tail.empty() && tail.back() == '.') tail.remove_suffix(1);
  if (tail.empty()) return Verdict::BlockMalformed;
  if (tail.find('.') == std::string_view::npos) {
    // The last label is <anything> + tail: digits, or 0x + hex with the prefix (or its "0") supplied by the fold.
    bool number = tail.find_first_not_of("0123456789") == std::string_view::npos || IsHexDigits(tail) ||
                  (tail[0] == 'x' && IsHexDigits(tail.substr(1))) ||
                  (tail.size() >= 2 && tail[0] == '0' && tail[1] == 'x' && IsHexDigits(tail.substr(2)));
    if (number) return Verdict::BlockMalformed;
  }
  for (std::string_view suffix : kPrivateSuffixes) {
    if (IsSuffixOf(tail, suffix)) return Verdict::BlockLocalNetwork;
  }
  if (IsSuffixOf(tail, "localhost.localdomain")) return Verdict::BlockLocalNetwork;
  return Verdict::Allow;
}

// A name (never a number) with no dot but trailing ones.
bool IsSingleLabel(std::string_view host) {
  while (!host.empty() && host.back() == '.') host.remove_suffix(1);
  return !EndsInNumber(host) && host.find('.') == std::string_view::npos;
}

// The key of a private IPv4/IPv6 address or name; 127.0.0.1, ::1 and `localhost` are one.
std::string IPv4Key(uint32_t a) {
  if (a == 0x7F000001u) return "localhost";
  return std::to_string(a >> 24) + "." + std::to_string((a >> 16) & 0xFF) + "." + std::to_string((a >> 8) & 0xFF) + "." +
         std::to_string(a & 0xFF);
}

std::string IPv6Key(const std::array<uint16_t, 8>& a) {
  if (a == std::array<uint16_t, 8>{0, 0, 0, 0, 0, 0, 0, 1}) return "localhost";
  std::string key = "[";
  for (uint16_t piece : a) key += std::to_string(piece) + ":";
  return key + "]";
}

std::string NameKey(std::string_view host) {
  while (!host.empty() && host.back() == '.') host.remove_suffix(1);
  if (EndsInNumber(host)) {
    std::optional<uint32_t> v4 = ParseIPv4(host);
    return v4 ? IPv4Key(*v4) : "";
  }
  return std::string(host);
}

// Host verdict before origin is applied (BlockLocalNetwork is later relaxed for Person). `key` is set for a
// BlockLocalNetwork host read without a UTS 46 guess.
Verdict ClassifyAuthority(std::string_view authority, std::string* key = nullptr) {
  size_t at = authority.rfind('@');
  std::string_view hostPort = at == std::string_view::npos ? authority : authority.substr(at + 1);
  std::string_view host, port;
  bool bracketed = !hostPort.empty() && hostPort[0] == '[';
  if (bracketed) {
    size_t close = hostPort.find(']');
    if (close == std::string_view::npos) return Verdict::BlockMalformed;
    host = hostPort.substr(1, close - 1);
    std::string_view after = hostPort.substr(close + 1);
    if (!after.empty()) {
      if (after[0] != ':') return Verdict::BlockMalformed;
      port = after.substr(1);
    }
  } else {
    size_t colon = hostPort.find(':');
    host = hostPort.substr(0, colon);
    if (colon != std::string_view::npos) port = hostPort.substr(colon + 1);
  }
  uint32_t portValue = 0;
  for (char c : port) {
    if (!IsDigit(c)) return Verdict::BlockMalformed;
    portValue = portValue * 10 + static_cast<uint32_t>(c - '0');
    if (portValue > 65535) return Verdict::BlockMalformed;
  }
  if (host.empty()) return Verdict::BlockMalformed;
  if (bracketed) {
    std::optional<std::array<uint16_t, 8>> v6 = ParseIPv6(host);
    if (!v6) return Verdict::BlockMalformed;
    Verdict verdict = ClassifyIPv6(*v6);
    if (key && verdict == Verdict::BlockLocalNetwork) *key = IPv6Key(*v6);
    return verdict;
  }
  std::optional<NormalizedHost> normalized = NormalizeHost(host);
  if (!normalized || normalized->host.empty()) return Verdict::BlockMalformed;
  Verdict verdict = ClassifyName(normalized->host);
  // A single-label name is private (a LAN or tailnet host), judged only on a host read whole.
  if (verdict == Verdict::Allow && !normalized->foldTail && IsSingleLabel(normalized->host)) {
    verdict = Verdict::BlockLocalNetwork;
  }
  if (key && verdict == Verdict::BlockLocalNetwork && !normalized->foldTail) *key = NameKey(normalized->host);
  if (verdict != Verdict::Allow || !normalized->foldTail) return verdict;
  return FoldedTailVerdict(*normalized->foldTail);
}

}  // namespace

namespace {

// The authority of an http(s) URL, `rest` being what follows `scheme:`: any run of / and \ is skipped; it ends at
// / \ ? #. nullopt when there is none.
std::optional<std::string_view> Authority(std::string_view rest) {
  size_t start = rest.find_first_not_of("/\\");
  if (start == std::string_view::npos) return std::nullopt;
  rest.remove_prefix(start);
  return rest.substr(0, rest.find_first_of("/\\?#"));
}

}  // namespace

std::string PrivateHostKey(const std::string& url) {
  if (ClassifyUrl(url, Origin::Agent) != Verdict::BlockLocalNetwork) return "";
  std::optional<std::string_view> authority = Authority(std::string_view(url).substr(url.find(':') + 1));
  std::string key;
  if (authority) ClassifyAuthority(*authority, &key);
  return key;
}

Verdict ClassifyUrl(const std::string& url, Origin origin, std::string_view allowed) {
  if (url.empty() || url.size() > kMaxUrlLength) return Verdict::BlockMalformed;
  // Chromium strips or drops whitespace/controls; refuse instead of guessing how.
  for (char ch : url) {
    auto c = static_cast<unsigned char>(ch);
    if (c <= 0x20 || c == 0x7F) return Verdict::BlockMalformed;
  }
  size_t colon = url.find(':');
  if (colon == std::string::npos || colon == 0 || !IsAlpha(url[0])) return Verdict::BlockMalformed;
  std::string scheme;
  for (size_t i = 0; i < colon; ++i) {
    char c = url[i];
    if (!IsAlpha(c) && !IsDigit(c) && c != '+' && c != '-' && c != '.') return Verdict::BlockMalformed;
    scheme.push_back(Lower(c));
  }
  std::string_view rest = std::string_view(url).substr(colon + 1);
  if (scheme == "about") {
    return rest == "blank" && origin == Origin::Person ? Verdict::Allow : Verdict::BlockScheme;
  }
  // Local files (ADR 0022): only Chromium's canonical form (empty host, no backslash). Http(s) pages reaching
  // file:// is Chromium's own block; the agent's cdp Page.navigate stays http(s)-only (CheckNavigation).
  if (scheme == "file") return IsLocalFileUrl(url) ? Verdict::Allow : Verdict::BlockScheme;
  if (scheme != "http" && scheme != "https") return Verdict::BlockScheme;
  std::optional<std::string_view> authority = Authority(rest);
  if (!authority) return Verdict::BlockMalformed;
  std::string key;
  Verdict verdict = ClassifyAuthority(*authority, &key);
  if (verdict != Verdict::BlockLocalNetwork) return verdict;
  if (origin == Origin::Person || (!allowed.empty() && key == allowed)) return Verdict::Allow;
  return verdict;
}

bool IsLocalFileUrl(std::string_view url) {
  if (url.size() < 8) return false;
  for (size_t i = 0; i < 5; ++i) {
    if (Lower(url[i]) != "file:"[i]) return false;
  }
  return url.substr(5, 3) == "///" && url.find('\\') == std::string_view::npos;
}

const char* VerdictReason(Verdict v) {
  switch (v) {
    case Verdict::Allow: return "";
    case Verdict::BlockScheme: return "scheme";
    case Verdict::BlockLinkLocal: return "link-local";
    case Verdict::BlockLocalNetwork: return "local-network";
    case Verdict::BlockMalformed: return "malformed";
  }
  return "malformed";
}

}  // namespace pbh
