// Table-driven tests for pbh::ClassifyUrl. Each row: url, verdict for Origin::Agent, verdict for Origin::Person.
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

#include "../src/policy.h"
#include "test_main.h"

using pbh::ClassifyUrl;
using pbh::Origin;
using pbh::Verdict;

namespace {
constexpr Verdict kAllow = Verdict::Allow;
constexpr Verdict kScheme = Verdict::BlockScheme;
constexpr Verdict kLinkLocal = Verdict::BlockLinkLocal;
constexpr Verdict kLocal = Verdict::BlockLocalNetwork;
constexpr Verdict kMalformed = Verdict::BlockMalformed;

struct Row {
  std::string url;
  Verdict agent;
  Verdict person;
};

const char* Name(Verdict v) {
  switch (v) {
    case Verdict::Allow: return "Allow";
    case Verdict::BlockScheme: return "BlockScheme";
    case Verdict::BlockLinkLocal: return "BlockLinkLocal";
    case Verdict::BlockLocalNetwork: return "BlockLocalNetwork";
    case Verdict::BlockMalformed: return "BlockMalformed";
  }
  return "?";
}

void Expect(const Row& row) {
  for (Origin origin : {Origin::Agent, Origin::Person}) {
    Verdict want = origin == Origin::Agent ? row.agent : row.person;
    Verdict got = ClassifyUrl(row.url, origin);
    std::string context = (origin == Origin::Agent ? "agent " : "person ") + row.url.substr(0, 120) +
                          " want " + Name(want) + " got " + Name(got);
    CHECK_CTX(got == want, context.c_str());
  }
}

std::vector<Row> Rows() {
  return {
      // Public hosts: allowed for both origins.
      {"https://example.com", kAllow, kAllow},
      {"http://example.com/", kAllow, kAllow},
      {"HTTPS://EXAMPLE.COM/x", kAllow, kAllow},
      {"HtTp://example.com/", kAllow, kAllow},
      {"http://example.com:8080/a?b#c", kAllow, kAllow},
      {"https://example.com:443", kAllow, kAllow},
      {"http://example.com:/", kAllow, kAllow},
      {"http://example.com:0/", kAllow, kAllow},
      {"http://example.com:65535/", kAllow, kAllow},
      {"http://example.com./", kAllow, kAllow},
      {"http:example.com", kAllow, kAllow},
      {"http://8.8.8.8/", kAllow, kAllow},
      {"http://[2001:4860:4860::8888]/", kAllow, kAllow},
      {"http://172.15.255.255/", kAllow, kAllow},
      {"http://172.32.0.1/", kAllow, kAllow},
      {"http://192.169.0.1/", kAllow, kAllow},
      {"http://11.0.0.1/", kAllow, kAllow},
      {"http://169.253.255.255/", kAllow, kAllow},
      {"http://169.255.0.1/", kAllow, kAllow},
      {"http://[fe7f::1]/", kAllow, kAllow},
      {"http://[fbff::1]/", kAllow, kAllow},
      {"http://[ff00::1]/", kLocal, kAllow},  // multicast (cosmetic)
      {"http://[ff02::1]/", kLocal, kAllow},
      {"http://[feff::1]/", kLocal, kAllow},  // fec0::/10 site-local
      {"http://[fec0::1]/", kLocal, kAllow},
      {"http://[fef0::1]/", kLocal, kAllow},
      {"http://[::ffff:0:7f00:1]/", kLocal, kAllow},  // IPv4-translated ::ffff:0:0:0/96
      {"http://[::ffff:0:a9fe:a9fe]/", kLinkLocal, kLinkLocal},
      {"http://[::ffff:0:808:808]/", kAllow, kAllow},
      {"http://[::fffe:0:7f00:1]/", kAllow, kAllow},
      // Multicast / broadcast (cosmetic: unreachable over HTTP anyway).
      {"http://224.0.0.1/", kLocal, kAllow},
      {"http://239.255.255.250/", kLocal, kAllow},
      {"http://255.255.255.255/", kLocal, kAllow},
      {"http://223.255.255.255/", kAllow, kAllow},
      {"http://localhost.localdomain/", kLocal, kAllow},
      {"http://LOCALHOST.localdomain./", kLocal, kAllow},
      {"http://localdomain/", kLocal, kAllow},  // single label
      // Private names beyond .local (ADR 0024).
      {"http://nas/", kLocal, kAllow},
      {"http://mac-mini:8080/", kLocal, kAllow},
      {"http://nas.lan/", kLocal, kAllow},
      {"http://router.home.arpa./", kLocal, kAllow},
      {"http://db.corp.internal/", kLocal, kAllow},
      {"http://nas.tail123.ts.net/", kLocal, kAllow},
      {"http://NAS.Tail123.TS.NET/", kLocal, kAllow},
      {"http://lan.example.com/", kAllow, kAllow},
      {"http://ts.net.example.com/", kAllow, kAllow},
      {"http://internal.example.com/", kAllow, kAllow},
      // CGNAT 100.64/10 (tailnets): LAN equivalent.
      {"http://100.63.255.255/", kAllow, kAllow},
      {"http://100.64.0.0/", kLocal, kAllow},
      {"http://100.64.0.1/", kLocal, kAllow},
      {"http://100.100.100.100/", kLocal, kAllow},
      {"http://100.127.255.255/", kLocal, kAllow},
      {"http://100.128.0.0/", kAllow, kAllow},
      {"http://1681915905/", kLocal, kAllow},  // 100.64.0.1
      {"http://[::ffff:100.64.0.1]/", kLocal, kAllow},
      {"http://[::ffff:6440:1]/", kLocal, kAllow},
      {"http://[64:ff9b::100.64.0.1]/", kLocal, kAllow},
      {"http://[64:ff9b::6440:1]/", kLocal, kAllow},
      {"http://[::ffff:100.128.0.0]/", kAllow, kAllow},
      // Trailing-dot runs after a number still parse as IPv4.
      {"http://127.0.0.1../", kLocal, kAllow},
      {"http://127.1../", kLocal, kAllow},
      {"http://169.254.169.254.../", kLinkLocal, kLinkLocal},
      {"http://8.8.8.8../", kAllow, kAllow},
      {"http://256.0.0.1../", kMalformed, kMalformed},
      {"http://[fe00::1]/", kAllow, kAllow},
      {"http://localhost.example.com/", kAllow, kAllow},
      {"http://notlocalhost.com/", kAllow, kAllow},
      {"http://local.example.com/", kAllow, kAllow},
      {"http://example.local.com/", kAllow, kAllow},
      {"http://xn--bcher-kva.example/", kAllow, kAllow},
      {"http://b\xC3\xBC" "cher.example/", kAllow, kAllow},
      {"https://example.com/" + std::string(100000, 'a'), kAllow, kAllow},

      // Userinfo is ignored; the real host decides.
      {"http://127.0.0.1@example.com/", kAllow, kAllow},
      {"http://user:pass@example.com/", kAllow, kAllow},
      {"http://localhost:3000@example.com/", kAllow, kAllow},
      {"http://example.com@127.0.0.1/", kLocal, kAllow},
      {"http://user@127.0.0.1:80/", kLocal, kAllow},
      {"http://a@b@127.0.0.1/", kLocal, kAllow},
      {"http://user@169.254.169.254:80/", kLinkLocal, kLinkLocal},

      // Authority ends at / \ ? # (WHATWG special-scheme rules).
      {"http://example.com#@127.0.0.1/", kAllow, kAllow},
      {"http://example.com?@127.0.0.1/", kAllow, kAllow},
      {"http://example.com\\@127.0.0.1/", kAllow, kAllow},
      {"http://example.com/@127.0.0.1/", kAllow, kAllow},
      {"http:127.0.0.1", kLocal, kAllow},
      {"http:/127.0.0.1/", kLocal, kAllow},
      {"http:\\\\127.0.0.1/", kLocal, kAllow},
      {"http:/\\/127.0.0.1/", kLocal, kAllow},
      {"https:////127.0.0.1/", kLocal, kAllow},

      // Link-local: blocked for both origins.
      {"http://169.254.169.254/", kLinkLocal, kLinkLocal},
      {"http://169.254.169.254/latest/meta-data/", kLinkLocal, kLinkLocal},
      {"http://169.254.0.1/", kLinkLocal, kLinkLocal},
      {"http://169.254.169.254./", kLinkLocal, kLinkLocal},
      {"http://2852039166/", kLinkLocal, kLinkLocal},
      {"http://0xa9fea9fe/", kLinkLocal, kLinkLocal},
      {"http://0XA9FEA9FE/", kLinkLocal, kLinkLocal},
      {"http://0251.0376.0251.0376/", kLinkLocal, kLinkLocal},
      {"http://169.0xfe.43518/", kLinkLocal, kLinkLocal},
      {"http://169.254.43518/", kLinkLocal, kLinkLocal},
      {"http://%31%36%39.254.169.254/", kLinkLocal, kLinkLocal},
      {"http://[fe80::1]/", kLinkLocal, kLinkLocal},
      {"http://[FE80::1]:8080/", kLinkLocal, kLinkLocal},
      {"http://[febf:ffff::1]/", kLinkLocal, kLinkLocal},
      {"http://[::ffff:169.254.169.254]/", kLinkLocal, kLinkLocal},
      {"http://[::ffff:a9fe:a9fe]/", kLinkLocal, kLinkLocal},
      {"http://[64:ff9b::a9fe:a9fe]/", kLinkLocal, kLinkLocal},

      // Loopback: blocked for Agent only.
      {"http://127.0.0.1/", kLocal, kAllow},
      {"http://127.0.0.1:80/", kLocal, kAllow},
      {"http://127.0.0.1:/", kLocal, kAllow},
      {"http://127.255.255.254/", kLocal, kAllow},
      {"http://127.1/", kLocal, kAllow},
      {"http://127.0.1/", kLocal, kAllow},
      {"http://2130706433/", kLocal, kAllow},
      {"http://0x7f.1/", kLocal, kAllow},
      {"http://0x7f000001/", kLocal, kAllow},
      {"http://0177.0.0.1/", kLocal, kAllow},
      {"http://017700000001/", kLocal, kAllow},
      {"http://0x7f.0.0.0x1/", kLocal, kAllow},
      {"http://127.0.0.1./", kLocal, kAllow},
      {"HTTP://127.0.0.1/", kLocal, kAllow},
      {"http://%31%32%37.0.0.1/", kLocal, kAllow},
      {"http://[::1]/", kLocal, kAllow},
      {"http://[::1]:3000/", kLocal, kAllow},
      {"http://[0:0:0:0:0:0:0:1]/", kLocal, kAllow},
      {"http://[0000::0001]/", kLocal, kAllow},
      {"http://[::ffff:127.0.0.1]/", kLocal, kAllow},
      {"http://[::ffff:7f00:1]/", kLocal, kAllow},
      {"http://[0:0:0:0:0:ffff:127.0.0.1]/", kLocal, kAllow},
      {"http://[::127.0.0.1]/", kLocal, kAllow},
      {"http://[64:ff9b::7f00:1]/", kLocal, kAllow},
      {"http://[::]/", kLocal, kAllow},
      {"http://0.0.0.0/", kLocal, kAllow},
      {"http://0/", kLocal, kAllow},
      {"http://0x/", kLocal, kAllow},
      {"http://localhost/", kLocal, kAllow},
      {"http://localhost:3000", kLocal, kAllow},
      {"http://LOCALHOST/", kLocal, kAllow},
      {"http://localhost./", kLocal, kAllow},
      {"http://localhost../", kLocal, kAllow},
      {"http://foo.localhost/", kLocal, kAllow},
      {"http://a.b.LocalHost:8080/", kLocal, kAllow},
      {"http://%6c%6f%63%61%6c%68%6f%73%74/", kLocal, kAllow},
      // Fullwidth forms and ideographic full stops (IDNA maps them to ASCII).
      {"http://\xEF\xBD\x8C\xEF\xBD\x8F\xEF\xBD\x83\xEF\xBD\x81\xEF\xBD\x8C\xEF\xBD\x88\xEF\xBD\x8F\xEF\xBD\x93\xEF\xBD\x94/",
       kLocal, kAllow},
      {"http://127\xE3\x80\x82" "0\xE3\x80\x82" "0\xE3\x80\x82" "1/", kLocal, kAllow},
      {"http://127\xEF\xBC\x8E" "0.0\xEF\xBD\xA1" "1/", kLocal, kAllow},
      {"http://\xEF\xBC\x91\xEF\xBC\x92\xEF\xBC\x97.0.0.1/", kLocal, kAllow},

      // RFC 1918 / ULA / mDNS: blocked for Agent only.
      {"http://10.0.0.1/", kLocal, kAllow},
      {"http://10.255.255.255/", kLocal, kAllow},
      {"http://167772161/", kLocal, kAllow},
      {"http://172.16.0.1/", kLocal, kAllow},
      {"http://172.31.255.255/", kLocal, kAllow},
      {"http://192.168.1.1/", kLocal, kAllow},
      {"http://0xc0.0xa8.1.1/", kLocal, kAllow},
      {"http://[::ffff:10.0.0.1]/", kLocal, kAllow},
      {"http://[::ffff:c0a8:101]/", kLocal, kAllow},
      {"http://[fc00::1]/", kLocal, kAllow},
      {"http://[fd12:3456::1]/", kLocal, kAllow},
      {"http://[fdff:ffff::1]/", kLocal, kAllow},
      {"http://printer.local/", kLocal, kAllow},
      {"http://printer.local./", kLocal, kAllow},
      {"http://My-Mac.LOCAL:8080/", kLocal, kAllow},

      // Schemes.
      {"javascript:alert(1)", kScheme, kScheme},
      {"JAVASCRIPT:alert(1)", kScheme, kScheme},
      {"JavaScript://example.com/%0aalert(1)", kScheme, kScheme},
      {"javascript:", kScheme, kScheme},
      // Local files (ADR 0022): Chromium's canonical form only (empty host); http(s) pages reaching file:// is Chromium's block.
      {"file:///etc/passwd", kAllow, kAllow},
      {"FILE:///tmp/mock/index.html", kAllow, kAllow},
      {"file:///", kAllow, kAllow},
      {"file://localhost/etc/passwd", kScheme, kScheme},
      {"file://server/share/x.html", kScheme, kScheme},
      {"file:/etc/passwd", kScheme, kScheme},
      {"file:etc/passwd", kScheme, kScheme},
      {"file://", kScheme, kScheme},
      {"file:///tmp/a\\b", kScheme, kScheme},
      {"data:text/html,<b>x</b>", kScheme, kScheme},
      {"blob:https://example.com/0b0f3c6e", kScheme, kScheme},
      {"chrome://settings", kScheme, kScheme},
      {"chrome-extension://abc/x.html", kScheme, kScheme},
      {"devtools://devtools/bundled/inspector.html", kScheme, kScheme},
      {"view-source:https://example.com", kScheme, kScheme},
      {"filesystem:http://example.com/temporary/x", kScheme, kScheme},
      {"ftp://example.com/", kScheme, kScheme},
      {"ws://example.com/", kScheme, kScheme},
      {"mailto:a@example.com", kScheme, kScheme},
      {"localhost:3000", kScheme, kScheme},
      {"about:blank", kScheme, kAllow},
      {"ABOUT:blank", kScheme, kAllow},
      {"about:srcdoc", kScheme, kScheme},
      {"about:blank#x", kScheme, kScheme},
      {"about:blank?x", kScheme, kScheme},
      {"about:", kScheme, kScheme},

      // Malformed.
      {"", kMalformed, kMalformed},
      {"garbage", kMalformed, kMalformed},
      {"example.com", kMalformed, kMalformed},
      {"://example.com", kMalformed, kMalformed},
      {":", kMalformed, kMalformed},
      {"1http://example.com/", kMalformed, kMalformed},
      {"ht tp://example.com/", kMalformed, kMalformed},
      {"http://", kMalformed, kMalformed},
      {"http:", kMalformed, kMalformed},
      {"http:///", kMalformed, kMalformed},
      {"http://@/", kMalformed, kMalformed},
      {"http://user@", kMalformed, kMalformed},
      {"http://user:pass@:80/", kMalformed, kMalformed},
      {"http://:80/", kMalformed, kMalformed},
      {"http://.", kMalformed, kMalformed},
      {"http://example.com:99999/", kMalformed, kMalformed},
      {"http://example.com:65536/", kMalformed, kMalformed},
      {"http://127.0.0.1:8a/", kMalformed, kMalformed},
      {"http://127.0.0.1:-1/", kMalformed, kMalformed},
      {"http://127.0.0.1:0x50/", kMalformed, kMalformed},
      {"http://[::1/", kMalformed, kMalformed},
      {"http://[::1]x/", kMalformed, kMalformed},
      {"http://::1/", kMalformed, kMalformed},
      {"http://[fe80::1%25en0]/", kMalformed, kMalformed},
      {"http://[1:2:3:4:5:6:7:8:9]/", kMalformed, kMalformed},
      {"http://[1::2::3]/", kMalformed, kMalformed},
      {"http://[12345::1]/", kMalformed, kMalformed},
      {"http://[::ffff:127.0.0.256]/", kMalformed, kMalformed},
      {"http://[::ffff:0x7f.0.0.1]/", kMalformed, kMalformed},
      {"http://[]/", kMalformed, kMalformed},
      {"http://4294967296/", kMalformed, kMalformed},
      {"http://256.0.0.1/", kMalformed, kMalformed},
      {"http://1.2.3.4.5/", kMalformed, kMalformed},
      {"http://1.2.3.09/", kMalformed, kMalformed},
      {"http://0x1g/", kLocal, kAllow},  // not a number: a (bogus) domain, DNS decides
      {"http://1..2/", kMalformed, kMalformed},
      {"http://99999999999999999999999/", kMalformed, kMalformed},
      {"http://%zz/", kMalformed, kMalformed},
      {"http://exa%00mple.com/", kMalformed, kMalformed},
      {"http://exa%2fmple.com/", kMalformed, kMalformed},
      {"http://a<b/", kMalformed, kMalformed},
      {"http://a^b/", kMalformed, kMalformed},
      {"http://a|b/", kMalformed, kMalformed},
      {"http://ex\x80" "ample.com/", kMalformed, kMalformed},
      {"http://\xF0\x9D\x9F\x8F\xF0\x9D\x9F\x90\xF0\x9D\x9F\x95.0.0.1/", kMalformed, kMalformed},  // math bold digits
      // Whitespace and control characters anywhere.
      {" http://example.com/", kMalformed, kMalformed},
      {"http://example.com/ ", kMalformed, kMalformed},
      {"http://exa mple.com/", kMalformed, kMalformed},
      {"http://example.com/\n", kMalformed, kMalformed},
      {"http://exam\tple.com/", kMalformed, kMalformed},
      {"http://127.0.0\r.1/", kMalformed, kMalformed},
      {"java\nscript:alert(1)", kMalformed, kMalformed},
      {"http://example.com/\x01", kMalformed, kMalformed},
      {"http://\x7f/", kMalformed, kMalformed},
      {std::string("http://exa\0mple.com/", 20), kMalformed, kMalformed},
      // Over the length cap (Chromium's 2 MiB).
      {"https://example.com/" + std::string(2 * 1024 * 1024, 'a'), kMalformed, kMalformed},

      // UTS 46 compatibility folding (U+FB05/FB06 -> "st"): Chromium would reach localhost.
      {"http://localho%EF%AC%86/", kMalformed, kMalformed},
      {"http://localho\xEF\xAC\x86:3000/", kMalformed, kMalformed},
      {"http://x.localho\xEF\xAC\x85/", kMalformed, kMalformed},
      // Non-ASCII that may fold to ASCII or vanish, outside the hard-reject list: classified by the ASCII tail after
      // the last such char (it could expand to anything). U+0101 a-macron, U+00DF sharp s.
      {"http://localho\xC4\x81/", kMalformed, kMalformed},    // tail "" could be a number
      {"http://localho\xC3\x9F/", kMalformed, kMalformed},
      {"http://\xC4\x81" "1/", kMalformed, kMalformed},       // tail "1"
      {"http://\xC4\x81" "cafe/", kMalformed, kMalformed},    // could be 0xcafe
      {"http://\xC4\x81" "x7f000001/", kMalformed, kMalformed},
      {"http://\xC4\x81" "host/", kLocal, kAllow},            // could be localhost
      {"http://\xC4\x81" "localhost/", kLocal, kAllow},       // could be x.localhost
      {"http://x.\xC4\x81" "l/", kLocal, kAllow},             // could be x.local
      {"http://\xC4\x81" "calhost.localdomain/", kLocal, kAllow},
      {"http://\xC4\x81.com/", kAllow, kAllow},
      {"http://\xC4\x81" "x.example/", kAllow, kAllow},
      {"http://m\xC3\xBCller/", kLocal, kAllow},                // Latin-1 letters never fold to ASCII
      {"http://\xD0\xBF\xD1\x80\xD0\xB8\xD0\xBC\xD0\xB5\xD1\x80.\xD1\x80\xD1\x84/", kAllow, kAllow},  // Cyrillic IDN TLD
      {"http://\xE4\xBE\x8B\xE3\x81\x88.\xE3\x83\x86\xE3\x82\xB9\xE3\x83\x88/", kAllow, kAllow},      // Japanese
      {"http://\xC4\xB0/", kMalformed, kMalformed},  // U+0130 -> "i" + combining dot
  };
}

// Compatibility code points that fold to ASCII (NFKC/UTS 46): every one is rejected outright, in any position,
// raw or percent-encoded.
void AppendFoldRows(std::vector<Row>& rows) {
  std::vector<uint32_t> points = {0x0132, 0x0133, 0x013F, 0x0140, 0x0149, 0x017F, 0x01F1, 0x01F2, 0x01F3};
  for (uint32_t cp = 0x01C4; cp <= 0x01CC; ++cp) points.push_back(cp);
  for (uint32_t cp = 0xFB00; cp <= 0xFB06; ++cp) points.push_back(cp);
  points.push_back(0xFB13);
  points.push_back(0xFB29);  // Hebrew alternative plus sign -> "+"
  points.push_back(0xFB4F);
  for (uint32_t cp : points) {
    std::string raw;
    if (cp < 0x800) {
      raw.push_back(static_cast<char>(0xC0 | (cp >> 6)));
      raw.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else {
      raw.push_back(static_cast<char>(0xE0 | (cp >> 12)));
      raw.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
      raw.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    }
    std::string encoded;
    for (char ch : raw) {
      static constexpr char kHex[] = "0123456789ABCDEF";
      auto c = static_cast<unsigned char>(ch);
      encoded += '%';
      encoded += kHex[c >> 4];
      encoded += kHex[c & 0xF];
    }
    for (const std::string& c : {raw, encoded}) {
      for (const std::string& host : {"localho" + c, "x.localho" + c, "x.loca" + c, c + ".localhost", c + ".local",
                                      "loc" + c + "host", c, c + ".example.com", "a" + c + "b.example.com"}) {
        rows.push_back({"http://" + host + "/", kMalformed, kMalformed});
        rows.push_back({"http://" + host + ":3000/", kMalformed, kMalformed});
      }
    }
  }
}
void TestPrivateHostKey() {
  using pbh::PrivateHostKey;
  for (const char* url : {"http://localhost:3000/", "http://127.0.0.1/", "https://[::1]:8443/x", "http://127.1/",
                          "http://LOCALHOST./", "http://[0:0:0:0:0:0:0:1]/"}) {
    CHECK_CTX(PrivateHostKey(url) == "localhost", url);
  }
  for (const char* url : {"https://example.com/", "http://8.8.8.8/", "http://169.254.169.254/", "file:///tmp/a",
                          "about:blank", "ws://127.0.0.1/", "http://127.0.0.1:x/", ""}) {
    CHECK_CTX(PrivateHostKey(url).empty(), url);
  }
  CHECK(!PrivateHostKey("http://nas.lan/").empty());
  CHECK(PrivateHostKey("http://nas.lan:81/a") == PrivateHostKey("https://NAS.LAN./b"));
  CHECK(PrivateHostKey("http://192.168.1.10/") == PrivateHostKey("http://0xc0a8010a/"));
  CHECK(PrivateHostKey("http://[fd00::1]/") == PrivateHostKey("http://[fd00:0::0001]/"));
  CHECK(PrivateHostKey("http://nas.lan/") != PrivateHostKey("http://other.lan/"));
  CHECK(PrivateHostKey("http://a.localhost/") != PrivateHostKey("http://localhost/"));
  CHECK(PrivateHostKey("http://127.0.0.2/") != PrivateHostKey("http://localhost/"));
  // The allowance opens that host alone, and never a link-local, scheme or malformed verdict.
  const std::string nas = PrivateHostKey("http://nas.lan/");
  CHECK(ClassifyUrl("http://nas.lan:9/x", Origin::Agent, nas) == kAllow);
  CHECK(ClassifyUrl("http://other.lan/", Origin::Agent, nas) == kLocal);
  CHECK(ClassifyUrl("http://localhost/", Origin::Agent, nas) == kLocal);
  CHECK(ClassifyUrl("http://127.0.0.1:5/", Origin::Agent, "localhost") == kAllow);
  CHECK(ClassifyUrl("http://169.254.169.254/", Origin::Agent, "localhost") == kLinkLocal);
  CHECK(ClassifyUrl("ftp://nas.lan/", Origin::Agent, nas) == kScheme);
}

}  // namespace

int main() {
  std::vector<Row> rows = Rows();
  AppendFoldRows(rows);
  for (const Row& row : rows) Expect(row);
  TestPrivateHostKey();

  CHECK(std::strcmp(pbh::VerdictReason(kAllow), "") == 0);
  CHECK(std::strcmp(pbh::VerdictReason(kScheme), "scheme") == 0);
  CHECK(std::strcmp(pbh::VerdictReason(kLinkLocal), "link-local") == 0);
  CHECK(std::strcmp(pbh::VerdictReason(kLocal), "local-network") == 0);
  CHECK(std::strcmp(pbh::VerdictReason(kMalformed), "malformed") == 0);
  return pbh_test::TestExit("policy_tests");
}
