// page_element.h (#1643): lookup args, script assembly, hostile answers, address cleaning, hover order.
// The arg maps and the clean answer are the rows of Swift BrowserPageElementTests: keep both in step.
#include "../src/page_element.h"

#include <string>
#include <vector>

#include "../src/page_rules.h"
#include "../src/protocol.h"
#include "../src/tab_manager.h"
#include "test_main.h"

using pbh::ArgMap;
using pbh::CleanElement;
using pbh::ElementArgs;
using pbh::ElementLookup;
using pbh::ElementScript;
using pbh::HoverLane;
using pbh::StripUserInfo;
using Move = pbh::ElementLookup::Move;

namespace {

bool Contains(const std::string& s, const std::string& part) { return s.find(part) != std::string::npos; }

std::string Json(const ArgMap& m) {
  std::string out = "{";
  for (const auto& [k, v] : m) out += (out.size() > 1 ? "," : "") + pbh::JsonQuote(k) + ":" + pbh::JsonQuote(v);
  return out + "}";
}

void TestArgs() {
  auto point = ElementArgs({{"x", "0.5"}, {"y", "0"}});
  CHECK(point && point->has_point && point->x == 0.5 && point->y == 0 && !point->hover && point->selector.empty());
  auto hover = ElementArgs({{"x", "1"}, {"y", "0.25"}, {"hover", "true"}});
  CHECK(hover && hover->hover && hover->x == 1);
  auto sel = ElementArgs({{"selector", "[\"#app\",\"button:nth-of-type(2)\"]"}});
  CHECK(sel && !sel->has_point && sel->selector.size() == 2 && sel->selector[1] == "button:nth-of-type(2)" &&
        sel->move == Move::None);
  auto parent = ElementArgs({{"selector", "[\"#a\"]"}, {"move", "parent"}});
  CHECK(parent && parent->move == Move::Parent);
  auto child = ElementArgs({{"selector", "[\"#a\"]"}, {"move", "child"}});
  CHECK(child && child->move == Move::Child && !child->has_point);
  auto under = ElementArgs({{"selector", "[\"#a\"]"}, {"move", "child"}, {"x", "0.5"}, {"y", "0.5"}});
  CHECK(under && under->move == Move::Child && under->has_point);

  std::string hops = "[\"a\"";
  for (size_t i = 1; i < pbh::kMaxElementHops; ++i) hops += ",\"a\"";
  CHECK(ElementArgs({{"selector", hops + "]"}}));
  CHECK(ElementArgs({{"selector", "[\"" + std::string(pbh::kMaxElementSelector, 'a') + "\"]"}}));
  const std::vector<ArgMap> bad = {
      {},
      {{"x", "0.5"}},
      {{"y", "0.5"}},
      {{"x", "-0.01"}, {"y", "0"}},
      {{"x", "0"}, {"y", "1.01"}},
      {{"x", "nan"}, {"y", "0"}},
      {{"x", ""}, {"y", "0"}},
      {{"x", "0"}, {"y", "0"}, {"hover", "false"}},
      {{"x", "0"}, {"y", "0"}, {"z", "1"}},
      {{"x", "0"}, {"y", "0"}, {"move", "child"}},
      {{"selector", "#a"}},
      {{"selector", "[]"}},
      {{"selector", "[\"\"]"}},
      {{"selector", "[1]"}},
      {{"selector", hops + ",\"a\"]"}},
      {{"selector", "[\"" + std::string(pbh::kMaxElementSelector + 1, 'a') + "\"]"}},
      {{"selector", "[\"#a\"]"}, {"move", "up"}},
      {{"selector", "[\"#a\"]"}, {"move", ""}},
      {{"selector", "[\"#a\"]"}, {"hover", "true"}},
      {{"selector", "[\"#a\"]"}, {"x", "0"}, {"y", "0"}},
      {{"selector", "[\"#a\"]"}, {"move", "parent"}, {"x", "0"}, {"y", "0"}},
      {{"selector", "[\"#a\"]"}, {"move", "child"}, {"x", "0"}},
  };
  for (const ArgMap& a : bad) CHECK_CTX(!ElementArgs(a), Json(a).c_str());
}

void TestScript() {
  ElementLookup l;
  l.has_point = true;
  l.x = 0.5;
  l.y = 0.25;
  std::string s = ElementScript(l);
  CHECK(Contains(s, "\"x\":0.5") && Contains(s, "\"y\":0.25"));
  // A selector only ever arrives as a JSON string literal.
  ElementLookup by;
  by.selector = {"a\"]});alert(1);//", "b\\\n\xE2\x80\xA8"};
  by.move = Move::Child;
  s = ElementScript(by);
  CHECK(Contains(s, "\"a\\\"]});alert(1);//\"") && Contains(s, "\"b\\\\\\n\\u2028\"") && Contains(s, "\"move\":\"child\""));
  CHECK(!Contains(s, "\"x\":"));
}

void TestUserInfo() {
  const struct {
    const char *in, *want;
  } rows[] = {
      {"https://example.com/a?b=c@d#e@f", "https://example.com/a?b=c@d#e@f"},
      {"https://user:pw@example.com/a", "https://example.com/a"},
      {"https://user@example.com", "https://example.com"},
      {"http://a@b@example.com:8080/@x", "http://example.com:8080/@x"},
      {"https://example.com?next=//u:p@h", "https://example.com?next=//u:p@h"},
      {"https://u:p@h\\@x/", "https://h\\@x/"},
      {"ftp://u:p@h/", "ftp://h/"},
      {"file:///Users/a@b/x.html", "file:///Users/a@b/x.html"},
      {"about:blank", "about:blank"},
      {"data:text/html,//a@b", "data:text/html,//a@b"},
      {"", ""},
  };
  for (auto& r : rows) CHECK_CTX(StripUserInfo(r.in) == r.want, r.in);
}

ArgMap Good() {
  return {{"url", "https://u:p@example.com/a"}, {"vw", "800"}, {"vh", "600"}, {"sx", "0"}, {"sy", "120.5"}, {"found", "1"},
          {"selector", "[\"#save\"]"}, {"tag", "button"}, {"role", "button"}, {"label", "Save"}, {"text", "Save it"},
          {"html", "<button id=\"save\">Save it</button>"}, {"x", "0.1"}, {"y", "-0.2"}, {"w", "0.25"}, {"h", "0.05"},
          {"shown", "1"}, {"frame", "0"}, {"field", ""}, {"styles", "[\"display: flex\",\"color: rgb(1, 2, 3)\"]"}};
}

void TestClean() {
  auto r = CleanElement(Json(Good()));
  ArgMap want = Good();
  want["url"] = "https://example.com/a";
  CHECK(r && *r == want);

  // Nothing found: only the page.
  ArgMap none = Good();
  none["found"] = "0";
  r = CleanElement(Json(none));
  CHECK(r && r->size() == 6 && r->at("found") == "0" && !r->count("text"));

  for (const char* bad : {"", "null", "[]", "\"x\"", "{", "{\"found\":1}", "{\"found\":\"1\",\"found\":\"1\"}", "{} x"}) {
    CHECK_CTX(!CleanElement(bad), bad);
  }
  // A page number that is no number, or a found element without a usable rectangle: refused.
  for (const char* key : {"vw", "vh", "sx", "sy", "x", "y", "w", "h", "found"}) {
    for (const char* v : {"", "x", "nan", "inf", "1e400", "99999999999"}) {
      ArgMap m = Good();
      m[key] = v;
      CHECK_CTX(!CleanElement(Json(m)), key);
    }
    ArgMap m = Good();
    m.erase(key);
    CHECK_CTX(!CleanElement(Json(m)), key);
  }
  for (const char* key : {"vw", "vh", "w", "h"}) {
    ArgMap m = Good();
    m[key] = "-1";
    CHECK_CTX(!CleanElement(Json(m)), key);
  }

  // Caps, cut at a code point; unknown keys dropped.
  ArgMap big = Good();
  const std::string euro = "\xE2\x82\xAC";
  std::string many;
  for (int i = 0; i < 3000; ++i) many += euro;
  for (const char* key : {"tag", "role", "label", "text", "html"}) big[key] = many;
  big["evil"] = "x";
  r = CleanElement(Json(big));
  CHECK(r && !r->count("evil"));
  const std::pair<const char*, size_t> caps[] = {{"tag", pbh::kMaxElementTag}, {"role", pbh::kMaxElementRole},
      {"label", pbh::kMaxElementLabel}, {"text", pbh::kMaxElementText}, {"html", pbh::kMaxElementHtml}};
  for (auto& [key, cap] : caps) CHECK_CTX(r && r->at(key).size() == cap / 3 * 3, key);

  // One line each: line breaks, control characters, line separators and direction overrides are gone.
  ArgMap lines = Good();
  lines["text"] = "a\nb\r\n\tc\x01\x7F" "d\xE2\x80\xA8" "e\xE2\x80\xAE" "f\xC2\x85g";
  r = CleanElement(Json(lines));
  CHECK(r && r->at("text") == "a b c d e f g");

  // Selector and styles: bad lists are emptied, long styles cut, too many dropped.
  for (const std::string& s : {std::string("#a"), std::string("[1]"), std::string("[\"\"]"), std::string(),
                               "[\"" + std::string(pbh::kMaxElementSelector + 1, 'a') + "\"]"}) {
    ArgMap m = Good();
    m["selector"] = s;
    r = CleanElement(Json(m));
    CHECK_CTX(r && r->at("selector") == "[]", s.c_str());
  }
  std::string styles = "[";
  for (size_t i = 0; i < pbh::kMaxElementStyles + 5; ++i) styles += std::string(i ? "," : "") + "\"a: " + std::string(500, 'b') + "\"";
  ArgMap st = Good();
  st["styles"] = styles + "]";
  r = CleanElement(Json(st));
  std::vector<std::string> list;
  CHECK(r && pbh::ParseStringArray(r->at("styles"), pbh::kMaxElementStyles, pbh::kMaxElementStyle, &list) &&
        list.size() == pbh::kMaxElementStyles && list[0].size() == pbh::kMaxElementStyle);

  // An address too long is dropped, not cut.
  ArgMap url = Good();
  url["url"] = "https://example.com/" + std::string(pbh::kMaxElementUrl, 'a');
  r = CleanElement(Json(url));
  CHECK(r && r->at("url").empty());

  // Fields: no text; a password keeps nothing but its label (and what pins it).
  for (const char* field : {"filled", "empty"}) {
    ArgMap m = Good();
    m["field"] = field;
    r = CleanElement(Json(m));
    CHECK_CTX(r && r->at("text").empty() && !r->at("html").empty() && r->at("field") == field, field);
  }
  ArgMap pw = Good();
  pw["field"] = "password";
  r = CleanElement(Json(pw));
  CHECK(r && r->at("text").empty() && r->at("html").empty() && r->at("styles") == "[]" && r->at("label") == "Save" &&
        r->at("selector") == "[\"#save\"]");
  // An unknown field state is treated as the strictest one.
  pw["field"] = "hunter2";
  r = CleanElement(Json(pw));
  CHECK(r && r->at("field") == "password" && r->at("html").empty());
}

void TestHover() {
  HoverLane lane;
  auto a = lane.Offer(1);
  CHECK(a.start == 1u && !a.superseded);
  auto b = lane.Offer(2);  // the running one is stale at once
  CHECK(!b.start && b.superseded == 1u);
  auto c = lane.Offer(3);  // the waiting one never runs
  CHECK(!c.start && c.superseded == 2u);
  auto d = lane.Done();
  CHECK(!d.answer && d.start == 3u);
  auto e = lane.Done();
  CHECK(e.answer && !e.start);
  auto f = lane.Offer(4);
  CHECK(f.start == 4u && !f.superseded);
  CHECK(lane.Done().answer);
}

void TestOps() {
  for (const char* op : {"element", "capture"}) {
    CHECK_CTX(pbh::IsTabOp(op), op);
    CHECK_CTX(!pbh::GivesAgentControl(op), op);
    CHECK_CTX(!pbh::IsInspectorSurfaceOp(op), op);
  }
}

}  // namespace

int main() {
  TestArgs();
  TestScript();
  TestUserInfo();
  TestClean();
  TestHover();
  TestOps();
  return pbh_test::TestExit("page_element");
}
