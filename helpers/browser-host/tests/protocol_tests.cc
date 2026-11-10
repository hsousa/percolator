// Tests for the host's NDJSON codec (pbh::ParseRequest, FormatReply, FormatEvent).
// Wire shape is the Swift side's (packages/PercolatorCore/Sources/PercolatorCore/Browser/BrowserHostProtocol.swift):
//   request (daemon -> host)  {"id":Int,"op":String,"tab":String?,"args":{String:String}}
//   reply   (host -> daemon)  {"id":Int,"ok":Bool,"code":String?,"message":String?,"result":{String:String}?}
//   event   (host -> daemon)  {"event":String,"tab":String?,"data":{String:String}}
#include <cstdint>
#include <map>
#include <string>
#include <vector>

#include "../src/protocol.h"
#include "test_main.h"

using pbh::FormatEvent;
using pbh::FormatReply;
using pbh::ParseRequest;
using pbh::Request;
using StringMap = std::map<std::string, std::string>;

namespace {
bool Parses(const std::string& line) {
  Request request;
  return ParseRequest(line, &request);
}

// The trailing object of a formatted line (`"result":{...}` / `"data":{...}` is always last).
std::string TrailingObject(const std::string& line, const std::string& key) {
  std::string marker = "\"" + key + "\":";
  size_t at = line.rfind(marker);
  if (at == std::string::npos || line.empty() || line.back() != '}') return "";
  return line.substr(at + marker.size(), line.size() - 1 - (at + marker.size()));
}

// Round trip: a map formatted by FormatEvent/FormatReply is accepted back as `args` by ParseRequest.
bool RoundTrips(const StringMap& map) {
  std::string event = FormatEvent("e", "t", map);
  std::string reply = FormatReply(1, true, "", "", map);
  // An empty result is omitted from a reply (Swift: `result` nil).
  std::string replyObject = map.empty() ? "{}" : TrailingObject(reply, "result");
  for (const std::string& object : {TrailingObject(event, "data"), replyObject}) {
    Request request;
    if (!ParseRequest("{\"id\":1,\"op\":\"o\",\"args\":" + object + "}", &request)) return false;
    if (request.args != map) return false;
  }
  return true;
}

bool NoRawControl(const std::string& line) {
  for (char ch : line) {
    auto c = static_cast<unsigned char>(ch);
    if (c < 0x20 || c == 0x7f) return false;
  }
  return true;
}

void TestGoodRequest() {
  // Exactly what Swift's JSONEncoder produces for BrowserHostRequest (key order irrelevant).
  Request request;
  CHECK(ParseRequest(R"({"id":7,"op":"nav","tab":"t1","args":{"url":"https://example.com","origin":"agent"}})",
                     &request));
  CHECK(request.id == 7);
  CHECK(request.op == "nav");
  CHECK(request.tab == "t1");
  CHECK(request.args.size() == 2);
  CHECK(request.args["url"] == "https://example.com");
  CHECK(request.args["origin"] == "agent");

  // Whitespace, unknown fields of any type, other key order, trailing newline, no tab.
  Request other;
  CHECK(ParseRequest(" { \"args\" : { } , \"extra\" : [1, -2.5e3, true, false, null, {\"x\": [\"y\"]}], "
                     "\"op\" : \"hello\" , \"id\" : 0 , \"more\": null }\n",
                     &other));
  CHECK(other.id == 0);
  CHECK(other.op == "hello");
  CHECK(other.tab.empty());
  CHECK(other.args.empty());

  Request crlf;
  CHECK(ParseRequest("{\"id\":1,\"op\":\"back\",\"tab\":\"a\",\"args\":{}}\r\n", &crlf));
  CHECK(crlf.tab == "a");

  // Missing args = empty; null tab = no tab; large id.
  Request bare;
  CHECK(ParseRequest(R"({"id":2147483647,"op":"hello","tab":null})", &bare));
  CHECK(bare.id == 2147483647);
  CHECK(bare.args.empty());
  CHECK(bare.tab.empty());

  // id is 64-bit like Swift's Int.
  Request wide;
  CHECK(ParseRequest(R"({"id":2147483648,"op":"x"})", &wide));
  CHECK(wide.id == 2147483648LL);
  CHECK(ParseRequest(R"({"id":4294967296,"op":"x"})", &wide));
  CHECK(wide.id == 4294967296LL);
  CHECK(ParseRequest(R"({"id":9223372036854775807,"op":"x"})", &wide));
  CHECK(wide.id == INT64_MAX);
  CHECK(ParseRequest(R"({"id":-9223372036854775808,"op":"x"})", &wide));
  CHECK(wide.id == INT64_MIN);
  CHECK(ParseRequest(R"({"id":-0,"op":"x"})", &wide));
  CHECK(wide.id == 0);
}

void TestRejectedRequests() {
  CHECK(!Parses(""));
  CHECK(!Parses("\n"));
  CHECK(!Parses("null"));
  CHECK(!Parses("[]"));
  CHECK(!Parses("\"x\""));
  CHECK(!Parses("{"));
  CHECK(!Parses(R"({"id":1,"op":"x","args":{}})" "x"));
  CHECK(!Parses(R"({"id":1,"op":"x","args":{}}{})"));
  CHECK(!Parses(R"({"id":1,"op":"x","args":{}})" "\n\n"));
  // Missing / wrong-typed required fields.
  CHECK(!Parses(R"({"id":1,"args":{}})"));
  CHECK(!Parses(R"({"op":"x","args":{}})"));
  CHECK(!Parses(R"({"id":1,"op":"","args":{}})"));
  CHECK(!Parses(R"({"id":1,"op":5,"args":{}})"));
  CHECK(!Parses(R"({"id":1,"op":null,"args":{}})"));
  CHECK(!Parses(R"({"id":"1","op":"x","args":{}})"));
  CHECK(!Parses(R"({"id":1.5,"op":"x","args":{}})"));
  CHECK(!Parses(R"({"id":1e2,"op":"x","args":{}})"));
  CHECK(!Parses(R"({"id":9223372036854775808,"op":"x","args":{}})"));
  CHECK(!Parses(R"({"id":-9223372036854775809,"op":"x","args":{}})"));
  CHECK(!Parses(R"({"id":18446744073709551616,"op":"x","args":{}})"));
  CHECK(!Parses(R"({"id":99999999999999999999,"op":"x","args":{}})"));
  CHECK(!Parses(R"({"id":-,"op":"x","args":{}})"));
  CHECK(!Parses(R"({"id":01,"op":"x","args":{}})"));
  CHECK(!Parses(R"({"id":1,"op":"x","tab":3,"args":{}})"));
  CHECK(!Parses(R"({"id":1,"op":"x","args":[]})"));
  CHECK(!Parses(R"({"id":1,"op":"x","args":null})"));
  CHECK(!Parses(R"({"id":1,"op":"x","args":"a"})"));
  // Non-string arg values.
  CHECK(!Parses(R"({"id":1,"op":"x","args":{"w":800}})"));
  CHECK(!Parses(R"({"id":1,"op":"x","args":{"on":true}})"));
  CHECK(!Parses(R"({"id":1,"op":"x","args":{"a":null}})"));
  CHECK(!Parses(R"({"id":1,"op":"x","args":{"a":{"b":"c"}}})"));
  CHECK(!Parses(R"({"id":1,"op":"x","args":{"a":["b"]}})"));
  // Duplicate keys (parser differentials).
  CHECK(!Parses(R"({"id":1,"op":"x","op":"y","args":{}})"));
  CHECK(!Parses(R"({"id":1,"op":"x","args":{"a":"1","a":"2"}})"));
  // Bad JSON.
  CHECK(!Parses(R"({'id':1,"op":"x"})"));
  CHECK(!Parses(R"({"id":1,"op":"x",})"));
  CHECK(!Parses(R"({"id":1,"op":"x","args":{},"u":tru})"));
  CHECK(!Parses(R"({"id":1,"op":"x","args":{},"u":01})"));
  CHECK(!Parses(R"({"id":1,"op":"x","args":{},"u":1.})"));
  CHECK(!Parses(R"({"id":1,"op":"x","args":{},"u":-})"));
  CHECK(!Parses(R"({"id":1,"op":"x","args":{},"u":.5})"));
  CHECK(!Parses(R"({"id":1,"op":"x","args":{},"u":NaN})"));
  CHECK(!Parses(R"({"id":1,"op":"x\q","args":{}})"));
  CHECK(!Parses(R"({"id":1,"op":"x\u12","args":{}})"));
  CHECK(!Parses(R"({"id":1,"op":"x\u12G4","args":{}})"));
  CHECK(!Parses("{\"id\":1,\"op\":\"x\ty\",\"args\":{}}"));   // raw control char in string
  CHECK(!Parses("{\"id\":1,\"op\":\"x\ny\",\"args\":{}}"));
  CHECK(!Parses(std::string("{\"id\":1,\"op\":\"x\0\",\"args\":{}}", 24)));
  CHECK(!Parses("{\"id\":1,\"op\":\"\xff\",\"args\":{}}"));      // invalid UTF-8
  CHECK(!Parses("{\"id\":1,\"op\":\"\xC0\xAF\",\"args\":{}}"));  // overlong
  CHECK(!Parses("{\"id\":1,\"op\":\"\xED\xA0\x80\",\"args\":{}}"));  // UTF-8-encoded surrogate
  CHECK(!Parses(R"({"id":1,"op":"\ud800","args":{}})"));        // lone high surrogate
  CHECK(!Parses(R"({"id":1,"op":"\udc00","args":{}})"));        // lone low surrogate
  CHECK(!Parses(R"({"id":1,"op":"\ud800A","args":{}})"));  // high + non-low
  // Deep nesting in an unknown field is bounded, not a stack overflow.
  CHECK(!Parses("{\"id\":1,\"op\":\"x\",\"u\":" + std::string(100000, '[') + std::string(100000, ']') + "}"));
  CHECK(Parses("{\"id\":1,\"op\":\"x\",\"u\":" + std::string(30, '[') + std::string(30, ']') + "}"));
}

void TestEscapesAndUnicode() {
  // Note: no raw literals for \u here; clang folds valid UCNs inside raw strings (surrogates survive).
  Request request;
  CHECK(ParseRequest("{\"id\":1,\"op\":\"cdp\",\"args\":{\"m\":\"{\\\"a\\\":\\\"b\\\\\\\\c\\\"}\\n\\t\\/\\b\\f\\r\","
                     "\"k\\u00e9y\":\"\\u00E9\\u4e2d\\ud83d\\ude00\"}}",
                     &request));
  CHECK(request.args.size() == 2);
  CHECK(request.args["m"] == "{\"a\":\"b\\\\c\"}\n\t/\b\f\r");
  CHECK(request.args["k\xC3\xA9y"] == "\xC3\xA9\xE4\xB8\xAD\xF0\x9F\x98\x80");
  // Raw (unescaped) UTF-8 passes through.
  Request raw;
  CHECK(ParseRequest("{\"id\":1,\"op\":\"x\",\"args\":{\"t\":\"\xE4\xB8\xAD\xF0\x9F\x98\x80\"}}", &raw));
  CHECK(raw.args["t"] == "\xE4\xB8\xAD\xF0\x9F\x98\x80");
  // \u0000 is a legal escape and yields a NUL byte.
  Request nul;
  CHECK(ParseRequest(R"({"id":1,"op":"x","args":{"a":"x\u0000y"}})", &nul));
  CHECK(nul.args["a"] == std::string("x\0y", 3));
}

void TestLineCap() {
  const size_t cap = 32u << 20;
  std::string head = "{\"id\":1,\"op\":\"cdp\",\"args\":{\"m\":\"";
  std::string tail = "\"}}";
  std::string fits = head + std::string(cap - head.size() - tail.size(), 'a') + tail;
  CHECK(fits.size() == cap);
  CHECK(Parses(fits));
  CHECK(Parses(fits + "\n"));
  std::string over = head + std::string(cap - head.size() - tail.size() + 1, 'a') + tail;
  CHECK(over.size() == cap + 1);
  CHECK(!Parses(over));
  CHECK(!Parses(over + "\n"));
}

std::string Line(const std::string& op, const std::string& argsObject) {
  return "{\"id\":1,\"op\":\"" + op + "\",\"args\":" + argsObject + "}";
}

void TestArgLimits() {
  CHECK(pbh::kMaxNonCdpLine == (size_t{2} << 20));
  CHECK(pbh::kMaxPreAuthLine == 512);
  // key count
  std::string many = "{";
  for (int i = 0; i < 32; i++) many += std::string(i ? "," : "") + "\"k" + std::to_string(i) + "\":\"v\"";
  CHECK(Parses(Line("x", many + "}")));
  CHECK(!Parses(Line("x", many + ",\"k32\":\"v\"}")));
  // key length
  CHECK(Parses(Line("x", "{\"" + std::string(64, 'k') + "\":\"v\"}")));
  CHECK(!Parses(Line("x", "{\"" + std::string(65, 'k') + "\":\"v\"}")));
  // value length
  CHECK(Parses(Line("x", "{\"a\":\"" + std::string(65536, 'v') + "\"}")));
  CHECK(!Parses(Line("x", "{\"a\":\"" + std::string(65537, 'v') + "\"}")));
  // The limit counts decoded bytes: 65536 escaped bytes are fine, 65537 are not.
  std::string escaped;
  for (int i = 0; i < 65536; i++) escaped += "\\n";
  CHECK(Parses(Line("x", "{\"a\":\"" + escaped + "\"}")));
  CHECK(!Parses(Line("x", "{\"a\":\"" + escaped + "\\n\"}")));
  // calls up to 1.1 MiB, only under that key
  CHECK(Parses(Line("input", "{\"calls\":\"" + std::string(1u << 20, 'c') + "\"}")));
  CHECK(Parses(Line("input", "{\"calls\":\"" + std::string(1153433, 'c') + "\"}")));
  CHECK(!Parses(Line("input", "{\"calls\":\"" + std::string(1153434, 'c') + "\"}")));
  CHECK(!Parses(Line("input", "{\"chars\":\"" + std::string(1u << 20, 'c') + "\"}")));
  // cdp `m` up to the line cap; other cdp args stay at 64 KiB
  CHECK(Parses(Line("cdp", "{\"m\":\"" + std::string(3u << 20, 'm') + "\"}")));
  CHECK(!Parses(Line("cdp", "{\"x\":\"" + std::string(65537, 'm') + "\"}")));
  CHECK(!Parses(Line("tab.create", "{\"m\":\"" + std::string(65537, 'm') + "\"}")));
  // A violation still lets PeekRequestId answer invalidRequest.
  int64_t id = 0;
  std::string bad = Line("x", "{\"a\":\"" + std::string(65537, 'v') + "\"}");
  CHECK(!Parses(bad) && pbh::PeekRequestId(bad, &id) && id == 1);
  // duplicate keys are still rejected
  CHECK(!Parses(Line("x", "{\"a\":\"1\",\"a\":\"2\"}")));
}

void TestNonCdpLineCap() {
  const size_t cap = 2u << 20;
  std::string head = "{\"id\":1,\"op\":\"input\",\"args\":{\"calls\":\"";
  std::string tail = "\"},\"pad\":\"";
  std::string end = "\"}";
  // 1.1 MiB calls + padding in an unknown field to hit the line size exactly.
  std::string base = head + std::string(1000000, 'c') + tail;
  std::string fits = base + std::string(cap - base.size() - end.size(), 'p') + end;
  CHECK(fits.size() == cap);
  CHECK(Parses(fits));
  CHECK(Parses(fits + "\n"));
  std::string over = base + std::string(cap - base.size() - end.size() + 1, 'p') + end;
  CHECK(over.size() == cap + 1);
  CHECK(!Parses(over));
  int64_t id = 0;
  CHECK(pbh::PeekRequestId(over, &id) && id == 1);
  // The same size is fine for cdp (line cap applies per op).
  std::string cdp = "{\"id\":1,\"op\":\"cdp\",\"args\":{\"m\":\"" + std::string(cap, 'm') + "\"}}";
  CHECK(cdp.size() > cap && Parses(cdp));
}

std::string Token(char c = 'a', size_t n = 64) { return std::string(n, c); }
std::string AuthLine(const std::string& token) {
  return "{\"id\":1,\"op\":\"auth\",\"args\":{\"token\":\"" + token + "\"}}";
}

void TestParseAuth() {
  std::string good = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
  auto t = pbh::ParseAuth(AuthLine(good));
  CHECK(t && *t == good);
  CHECK(pbh::ParseAuth(AuthLine(good) + "\n").has_value());
  CHECK(pbh::ParseAuth(AuthLine(good) + "\r\n").has_value());
  CHECK(!pbh::ParseAuth(AuthLine(Token('A'))));            // uppercase hex
  CHECK(!pbh::ParseAuth(AuthLine(Token('a', 63))));
  CHECK(!pbh::ParseAuth(AuthLine(Token('a', 65))));
  CHECK(!pbh::ParseAuth(AuthLine(Token('g'))));             // non-hex
  CHECK(!pbh::ParseAuth(AuthLine("")));
  CHECK(!pbh::ParseAuth(AuthLine(good.substr(0, 63) + "G")));
  CHECK(!pbh::ParseAuth("{\"id\":1,\"op\":\"auth\",\"args\":{}}"));
  CHECK(!pbh::ParseAuth("{\"id\":1,\"op\":\"auth\"}"));
  CHECK(!pbh::ParseAuth("{\"id\":1,\"op\":\"auth\",\"args\":{\"tok\":\"" + good + "\"}}"));
  CHECK(!pbh::ParseAuth("{\"id\":1,\"op\":\"auth\",\"args\":{\"token\":\"" + good + "\",\"x\":\"y\"}}"));
  CHECK(!pbh::ParseAuth("{\"id\":1,\"op\":\"hello\",\"args\":{\"token\":\"" + good + "\"}}"));
  CHECK(!pbh::ParseAuth("{\"id\":1,\"op\":\"Auth\",\"args\":{\"token\":\"" + good + "\"}}"));
  CHECK(!pbh::ParseAuth(""));
  CHECK(!pbh::ParseAuth("not json"));
  CHECK(!pbh::ParseAuth(AuthLine(good) + "x"));
  CHECK(!pbh::ParseAuth("{\"id\":1,\"op\":\"auth\",\"args\":{\"token\":\"" + good + "\",\"token\":\"" + good + "\"}}"));
  // A token containing a NUL (as \u0000) is not 64 hex digits.
  CHECK(!pbh::ParseAuth(AuthLine(good.substr(0, 63) + "\\u0000")));
}

void TestFormat() {
  // Exact lines the Swift codec decodes (BrowserHostCodec.decode: no "event" key => BrowserHostReply):
  //   {"id":3,"ok":true,"result":{"url":"https://example.com"}}
  //   {"id":4,"ok":false,"code":"blocked","message":"local-network"}
  //   {"id":5,"ok":true}
  //   {"event":"title","tab":"t1","data":{"title":"Hi"}}
  //   {"event":"ready","data":{"build":"1-2","version":"1"}}
  CHECK(FormatReply(3, true, "", "", {{"url", "https://example.com"}}) ==
        R"({"id":3,"ok":true,"result":{"url":"https://example.com"}})");
  CHECK(FormatReply(4, false, "blocked", "local-network", {}) ==
        R"({"id":4,"ok":false,"code":"blocked","message":"local-network"})");
  CHECK(FormatReply(5, true, "", "", {}) == R"({"id":5,"ok":true})");
  CHECK(FormatReply(-1, false, "bad", "", {}) == R"({"id":-1,"ok":false,"code":"bad"})");
  CHECK(FormatReply(4294967296LL, true, "", "", {}) == R"({"id":4294967296,"ok":true})");
  CHECK(FormatReply(INT64_MAX, true, "", "", {}) == R"({"id":9223372036854775807,"ok":true})");
  CHECK(FormatReply(INT64_MIN, true, "", "", {}) == R"({"id":-9223372036854775808,"ok":true})");
  CHECK(FormatEvent("title", "t1", {{"title", "Hi"}}) == R"({"event":"title","tab":"t1","data":{"title":"Hi"}})");
  CHECK(FormatEvent("ready", "", {{"version", "1"}, {"build", "1-2"}}) ==
        R"({"event":"ready","data":{"build":"1-2","version":"1"}})");
  CHECK(FormatEvent("loading", "t", {}) == R"({"event":"loading","tab":"t","data":{}})");
  // #415: an inspector surface's event (= BrowserHostProtocolTests.hostFormattedLinesDecode).
  CHECK(FormatEvent("inspector.closed", "t1#inspector", {{"reason", "crashed"}}) ==
        R"({"event":"inspector.closed","tab":"t1#inspector","data":{"reason":"crashed"}})");

  // Escaping.
  CHECK(FormatEvent("e", "", {{"q", "a\"b\\c/d"}}) == R"({"event":"e","data":{"q":"a\"b\\c/d"}})");
  CHECK(FormatEvent("e", "", {{"c", "\n\r\t\b\f"}}) == R"({"event":"e","data":{"c":"\n\r\t\b\f"}})");
  CHECK(FormatEvent("e", "", {{"c", std::string("\x01\x1f\x7f\0", 4)}}) ==
        R"({"event":"e","data":{"c":"\u0001\u001f\u007f\u0000"}})");
  // Not a raw literal: clang applies \u escapes inside raw strings.
  CHECK(FormatEvent("e", "", {{"u", "\xE2\x80\xA8\xE2\x80\xA9"}}) ==
        "{\"event\":\"e\",\"data\":{\"u\":\"\\u2028\\u2029\"}}");
  CHECK(FormatEvent("e", "", {{"u", "\xC3\xA9\xF0\x9F\x98\x80"}}) ==
        "{\"event\":\"e\",\"data\":{\"u\":\"\xC3\xA9\xF0\x9F\x98\x80\"}}");
  // Invalid UTF-8 becomes U+FFFD (Swift's JSONDecoder would reject the whole line).
  CHECK(FormatEvent("e", "", {{"b", "a\xff" "b\xC0\xAF" "c\xED\xA0\x80"}}) ==
        "{\"event\":\"e\",\"data\":{\"b\":\"a\xEF\xBF\xBD" "b\xEF\xBF\xBD\xEF\xBF\xBD" "c\xEF\xBF\xBD\xEF\xBF\xBD\xEF\xBF\xBD\"}}");
  CHECK(FormatEvent("e", "", {{"t", "\xE4\xB8"}}) == "{\"event\":\"e\",\"data\":{\"t\":\"\xEF\xBF\xBD\"}}");
  // Byte-identical to BrowserHostProtocolTests.hostFormattedLinesDecode's `escaped` (keep in sync).
  CHECK(FormatEvent("a\"b", "t\n",
                    {{"c", "\n\r\t\b\f"},
                     {"q", "a\"b\\c/d"},
                     {"u", std::string("\x01\x1f\x7f\0\xE2\x80\xA8\xE2\x80\xA9", 10)},
                     {"x", "\xC3\xA9\xF0\x9F\x98\x80"}}) ==
        "{\"event\":\"a\\\"b\",\"tab\":\"t\\n\",\"data\":{\"c\":\"\\n\\r\\t\\b\\f\",\"q\":\"a\\\"b\\\\c/d\","
        "\"u\":\"\\u0001\\u001f\\u007f\\u0000\\u2028\\u2029\",\"x\":\"\xC3\xA9\xF0\x9F\x98\x80\"}}");
  // Keys, event name, tab, code and message are escaped too.
  CHECK(FormatEvent("a\"b", "t\n", {{"k\\", "v"}}) == R"({"event":"a\"b","tab":"t\n","data":{"k\\":"v"}})");
  CHECK(FormatReply(1, false, "c\"", "m\r\n", {}) == R"({"id":1,"ok":false,"code":"c\"","message":"m\r\n"})");

  // No raw newline or control byte in any output.
  StringMap nasty = {{"a\nb", "c\r\nd"}, {"e", std::string("\0\x1b\x7f", 3)}, {"\t", "\"\\"}};
  CHECK(NoRawControl(FormatEvent("x\n", "y\r", nasty)));
  CHECK(NoRawControl(FormatReply(9, false, "c\n", "m\n", nasty)));

  // Round trips back through the request parser.
  CHECK(RoundTrips({}));
  CHECK(RoundTrips({{"a", "b"}}));
  CHECK(RoundTrips(nasty));
  CHECK(RoundTrips({{"cdp", R"({"method":"Runtime.evaluate","params":{"expression":"\"x\\n\""}})"}}));
  CHECK(RoundTrips({{"\xC3\xA9", "\xE4\xB8\xAD\xF0\x9F\x98\x80\xE2\x80\xA8"}}));
  std::string all;
  for (int c = 0; c < 0x80; ++c) all.push_back(static_cast<char>(c));
  CHECK(RoundTrips({{"all", all}}));
}
}  // namespace

void TestPeekRequestId() {
  struct Row {
    const char* line;
    bool found;
    int64_t id;
  };
  const Row rows[] = {
      {"{\"id\":7,\"op\":\"nav\",\"args\":{\"n\":1}}\n", true, 7},   // args value not a string
      {"{\"id\":8}", true, 8},                                       // no op
      {"{\"id\":9,\"op\":\"\"}", true, 9},                           // empty op
      {"{\"op\":\"x\",\"id\":-3,\"args\":[]}", true, -3},            // args not an object
      {"{\"id\":10,\"op\":\"x\"} trailing", true, 10},               // trailing data
      {"{\"id\":11,\"op\":\"x\",\"op\":\"y\"}", true, 11},           // duplicate key after the id
      {"{\"id\":12,\"op\":\"x\",", true, 12},                        // truncated after the id
      {"{\"op\":\"x\",\"id\":1,\"id\":2}", false, 0},                // ambiguous id
      {"{\"id\":\"5\",\"op\":\"x\"}", false, 0},                     // string id
      {"{\"id\":1.5,\"op\":\"x\"}", false, 0},                       // non-integer id
      {"{\"args\":{\"a\":\"b\"x},\"id\":3}", false, 0},              // broken before the id
      {"[1,2]", false, 0},
      {"{}", false, 0},
      {"", false, 0},
      {"not json", false, 0},
      {"{\"id\":99999999999999999999}", false, 0},                    // out of int64 range
  };
  for (const Row& r : rows) {
    int64_t id = 0;
    bool found = pbh::PeekRequestId(r.line, &id);
    CHECK_CTX(found == r.found, r.line);
    if (r.found) CHECK_CTX(id == r.id, r.line);
    Request ignored;
    CHECK_CTX(!ParseRequest(r.line, &ignored), r.line);  // only ever consulted for refused lines
  }
}

void TestStringArrays() {
  std::vector<std::string> v = {"keep"};
  CHECK(pbh::ParseStringArray("[]", 4, 16, &v) && v.empty());
  // Not raw literals where \u appears: clang applies \u escapes inside raw strings (see TestFormat).
  CHECK(pbh::ParseStringArray("[\"/a\", \"/b\\u00e9\\n\"]", 4, 16, &v) && v == (std::vector<std::string>{"/a", "/b\xC3\xA9\n"}));
  CHECK(pbh::ParseStringArray(" [ \"x\" ] ", 4, 16, &v) && v.size() == 1);
  CHECK(pbh::ParseStringArray(R"(["\/x"])", 4, 16, &v) && v[0] == "/x");
  std::vector<std::string> kept = {"kept"};
  CHECK(!pbh::ParseStringArray(R"(["a","b","c"])", 2, 16, &kept) && kept[0] == "kept");  // too many, out unchanged
  CHECK(!pbh::ParseStringArray(R"(["aaaaa"])", 4, 4, &kept));                             // item too long
  for (const char* bad : {"", "[", "]", "[1]", "[\"a\",]", "{\"a\":1}", "[\"a\"] x", "[\"\\ud800\"]", "[null]",
                          "[[\"a\"]]", "\"a\"", "[\"a\" \"b\"]"}) {
    CHECK_CTX(!pbh::ParseStringArray(bad, 4, 16, &kept), bad);
  }
  CHECK(!pbh::ParseStringArray(std::string("[\"a\xff\"]"), 4, 16, &kept));  // invalid UTF-8
  CHECK(pbh::JsonQuote("a\"b\n") == R"("a\"b\n")");
  CHECK(pbh::JsonQuote("\xff") == "\"\xEF\xBF\xBD\"");
  CHECK(pbh::JsonQuote("") == "\"\"");
}

int main() {
  TestPeekRequestId();
  TestGoodRequest();
  TestRejectedRequests();
  TestEscapesAndUnicode();
  TestLineCap();
  TestArgLimits();
  TestNonCdpLineCap();
  TestParseAuth();
  TestFormat();
  TestStringArrays();
  return pbh_test::TestExit("protocol_tests");
}
