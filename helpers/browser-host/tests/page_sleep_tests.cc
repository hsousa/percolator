// page_history.h and page_sleep.h (#1666): saved Back/Forward around Chromium's own list, the sleep check's answer.
#include "../src/page_history.h"
#include "../src/page_sleep.h"

#include <string>
#include <vector>

#include "test_main.h"

using pbh::ArgMap;
using pbh::HistoryItem;
using pbh::LiveHistory;
using pbh::PageHistory;
using Kind = PageHistory::Step::Kind;

namespace {

std::string U(const std::string& name) { return "https://x.test/" + name; }
HistoryItem I(const std::string& name) { return {U(name), name}; }
LiveHistory Live(const std::vector<std::string>& names, size_t index) {
  LiveHistory l;
  for (const std::string& n : names) l.items.push_back(I(n));
  l.index = index;
  return l;
}
std::string J(const std::vector<std::string>& names) {
  std::string out = "[";
  for (const std::string& n : names) out += (out.size() > 1 ? ",\"" : "\"") + U(n) + "\",\"" + n + "\"";
  return out + "]";
}

// The step's load of `name` commits and Chromium lists `names`.
bool Commit(PageHistory& h, const std::string& name, const std::vector<std::string>& names, size_t index) {
  h.Started(U(name));
  h.Committed();
  return h.Update(Live(names, index));
}

void TestLiveOnly() {
  PageHistory h;
  CHECK(!h.CanBack() && !h.CanForward() && h.BackJson() == "[]" && h.ForwardJson() == "[]");
  CHECK(h.Go(true).kind == Kind::None && h.Go(false).kind == Kind::None);
  CHECK(!h.Update(Live({"a", "b", "c"}, 1)));
  CHECK(h.CanBack() && h.CanForward());
  CHECK(h.BackJson() == J({"a"}) && h.ForwardJson() == J({"c"}));
  CHECK(h.Go(true).kind == Kind::Native && h.Go(false).kind == Kind::Native);
}

// back [a b] shown c forward [d e]: the whole list walked both ways, Chromium pruned after each saved step.
void TestSavedSteps() {
  PageHistory h;
  CHECK(h.Restore({{"back", J({"a", "b"})}, {"forward", J({"d", "e"})}}, ""));
  CHECK(h.CanBack() && h.CanForward());
  CHECK(!h.Update(Live({"c"}, 0)));
  CHECK(h.BackJson() == J({"a", "b"}) && h.ForwardJson() == J({"d", "e"}));

  PageHistory::Step s = h.Go(true);
  CHECK(s.kind == Kind::Load && s.url == U("b"));
  h.Started(U("b"));
  CHECK(!h.Update(Live({"c"}, 0)));  // still loading: nothing moved
  CHECK(h.BackJson() == J({"a", "b"}));
  h.Committed();
  CHECK(h.Update(Live({"c", "b"}, 1)));  // committed: prune
  CHECK(h.BackJson() == J({"a"}) && h.ForwardJson() == J({"c", "d", "e"}));
  CHECK(h.Go(true).kind == Kind::None);         // Chromium's list is not the real one yet
  CHECK(!h.Update(Live({"c", "b"}, 1)));        // a load state change before the prune answered
  CHECK(h.BackJson() == J({"a"}) && h.CanBack());
  h.Pruned(true);
  CHECK(!h.Update(Live({"b"}, 0)));
  CHECK(h.BackJson() == J({"a"}) && h.ForwardJson() == J({"c", "d", "e"}));

  s = h.Go(false);
  CHECK(s.kind == Kind::Load && s.url == U("c"));
  CHECK(Commit(h, "c", {"b", "c"}, 1));
  h.Pruned(true);
  CHECK(!h.Update(Live({"c"}, 0)));
  CHECK(h.BackJson() == J({"a", "b"}) && h.ForwardJson() == J({"d", "e"}));
}

// Back past Chromium's first entry with live entries after it: they become saved forward entries.
void TestStepFromLiveMiddle() {
  PageHistory h;
  CHECK(h.Restore({{"back", J({"a"})}}, ""));
  h.Update(Live({"b"}, 0));
  h.Update(Live({"b", "c"}, 1));
  CHECK(h.Go(true).kind == Kind::Native);
  h.Update(Live({"b", "c"}, 0));
  CHECK(h.Go(true).url == U("a"));
  CHECK(Commit(h, "a", {"b", "a"}, 1));  // Chromium dropped c for the load
  h.Pruned(true);
  h.Update(Live({"a"}, 0));
  CHECK(h.BackJson() == "[]" && h.ForwardJson() == J({"b", "c"}) && !h.CanBack());
}

void TestNewLinkDropsForward() {
  PageHistory h;
  CHECK(h.Restore({{"back", J({"a"})}, {"forward", J({"c"})}}, ""));
  h.Update(Live({"b"}, 0));
  h.Update(Live({"b", "x"}, 1));
  CHECK(!h.CanForward() && h.ForwardJson() == "[]" && h.BackJson() == J({"a", "b"}));
}

void TestAbandonedSteps() {
  PageHistory h;
  CHECK(h.Restore({{"back", J({"a"})}, {"forward", J({"c"})}}, ""));
  h.Update(Live({"b"}, 0));
  CHECK(h.Go(true).kind == Kind::Load);
  h.Started(U("x"));  // another link won
  CHECK(!h.Update(Live({"b", "x"}, 1)));
  CHECK(h.BackJson() == J({"a", "b"}) && !h.CanForward());

  PageHistory blocked;
  CHECK(blocked.Restore({{"back", J({"a"})}}, ""));
  blocked.Update(Live({"b"}, 0));
  CHECK(blocked.Go(true).kind == Kind::Load);
  blocked.Refused(U("other"));  // a frame's
  blocked.Refused(U("a"));
  CHECK(!blocked.Update(Live({"b", "y"}, 1)));  // no step left to commit
  blocked.Update(Live({"b"}, 0));
  CHECK(blocked.BackJson() == J({"a"}) && blocked.Go(true).kind == Kind::Load);
  CHECK(blocked.Go(true).kind == Kind::None);  // asked again while loading: nothing before its target

  PageHistory kept;  // the prune failed: Chromium's list stands alone
  CHECK(kept.Restore({{"back", J({"a", "b"})}}, ""));
  kept.Update(Live({"c"}, 0));
  kept.Go(true);
  CHECK(Commit(kept, "b", {"c", "b"}, 1));
  kept.Pruned(false);
  kept.Update(Live({"c", "b"}, 1));
  CHECK(kept.BackJson() == J({"c"}) && kept.ForwardJson() == "[]");
}

// Pressed twice: the second step starts from the first one's target. Back again to the shown page loads it anew.
void TestStepDuringAStep() {
  PageHistory h;
  CHECK(h.Restore({{"back", J({"a", "b"})}}, ""));
  h.Update(Live({"c"}, 0));
  CHECK(h.Go(true).url == U("b"));
  h.Started(U("b"));
  CHECK(h.Go(true).url == U("a"));
  CHECK(!h.Update(Live({"c"}, 0)));
  CHECK(Commit(h, "a", {"c", "a"}, 1) && h.Busy());
  CHECK(h.Go(false).kind == Kind::None);
  h.Pruned(true);
  h.Update(Live({"a"}, 0));
  CHECK(!h.Busy() && h.BackJson() == "[]" && h.ForwardJson() == J({"b", "c"}));

  PageHistory f;
  CHECK(f.Restore({{"back", J({"a", "b"})}}, ""));
  f.Update(Live({"c"}, 0));
  f.Go(true);
  f.Started(U("b"));
  CHECK(f.Go(false).url == U("c"));
  PageHistory q;  // the first load reports its start only after the second press
  CHECK(q.Restore({{"back", J({"a", "b"})}}, U("c")));
  q.Go(true);
  q.Started(U("c"));
  CHECK(q.Go(true).url == U("a"));
  q.Started(U("b"));
  CHECK(!Commit(q, "a", {"a"}, 0));
  CHECK(q.BackJson() == "[]" && q.CanForward());
  CHECK(!Commit(f, "c", {"c"}, 0));  // a reload: one entry, nothing to prune
  CHECK(!f.Busy() && f.BackJson() == J({"a", "b"}) && f.ForwardJson() == "[]");
}

// A step before the woken page has committed: the page being loaded keeps its place.
void TestStepBeforeTheFirstCommit() {
  PageHistory h;
  CHECK(h.Restore({{"back", J({"a", "b"})}, {"forward", J({"d"})}}, U("c")));
  CHECK(!h.Update({{{"", ""}}, 0}) && !h.Update({{{"about:blank", ""}}, 0}));  // Chromium's placeholder
  CHECK(h.Go(true).url == U("b"));
  h.Committed();  // c's own commit, late: not the step's
  CHECK(!h.Update(Live({"c"}, 0)));
  CHECK(h.BackJson() == J({"a", "b"}));
  h.Started(U("b"));
  h.Committed();
  CHECK(!h.Update(Live({"b"}, 0)));
  CHECK(h.BackJson() == J({"a"}) && h.CanBack() && h.CanForward());
  CHECK(h.ForwardJson().starts_with("[\"" + U("c") + "\""));
}

// pushState in the page still shown is not the step's commit.
void TestInPageChangeDuringAStep() {
  PageHistory h;
  CHECK(h.Restore({{"back", J({"a", "b"})}}, ""));
  h.Update(Live({"c"}, 0));
  h.Go(true);
  h.Started(U("b"));
  CHECK(!h.Update(Live({"c", "c2"}, 1)));
  h.Committed();
  CHECK(h.Update(Live({"c", "c2", "b"}, 2)));
  h.Pruned(true);
  h.Update(Live({"b"}, 0));
  CHECK(h.BackJson() == J({"a"}) && h.ForwardJson() == J({"c"}));
}

// A saved page that redirects to its neighbour: Back moves on instead of loading the shown address for ever.
void TestSavedEntryEqualToTheShown() {
  PageHistory h;
  CHECK(h.Restore({{"back", J({"x", "login", "dash"})}}, ""));
  h.Update(Live({"c"}, 0));
  CHECK(h.Go(true).url == U("dash"));
  CHECK(Commit(h, "dash", {"c", "login"}, 1));
  h.Pruned(true);
  h.Update(Live({"login"}, 0));
  CHECK(h.CanBack() && h.Go(true).url == U("x"));
  PageHistory only;
  CHECK(only.Restore({{"back", J({"a"})}}, U("a")));
  CHECK(!only.CanBack() && only.Go(true).kind == Kind::None);
}

// A form's result among the live entries is not loaded again by a later step.
void TestStepLeavesFormResults() {
  PageHistory h;
  CHECK(h.Restore({{"back", J({"a"})}}, ""));
  LiveHistory l = Live({"b", "order"}, 0);
  l.items[1].post = true;
  h.Update(l);
  CHECK(h.Go(true).url == U("a"));
  CHECK(Commit(h, "a", {"b", "a"}, 1));
  h.Pruned(true);
  h.Update(Live({"a"}, 0));
  CHECK(h.Go(false).url == U("b"));
  CHECK(Commit(h, "b", {"a", "b"}, 1));
  h.Pruned(true);
  h.Update(Live({"b"}, 0));
  CHECK(!h.CanForward());
}

void TestWhatIsSaved() {
  PageHistory h;
  LiveHistory l;
  l.items = {I("a"),
             {U("form"), "f", true},
             {"about:blank", ""},
             {"data:text/html,x", ""},
             {"chrome://version", ""},
             {U(std::string(pbh::kMaxHistoryUrl, 'u')), ""},
             {"file:///tmp/x.html", "x"},
             I("b"),
             I("b"),
             I("shown"),
             I("shown")};
  l.index = 10;
  h.Update(l);
  CHECK(h.BackJson() == "[\"" + U("a") + "\",\"a\",\"file:///tmp/x.html\",\"x\",\"" + U("b") + "\",\"b\"]");
  CHECK(!h.ShowsPost());
  l.index = 1;
  h.Update(l);
  CHECK(h.ShowsPost());

  std::vector<std::string> many;
  for (int i = 0; i < 120; ++i) many.push_back(std::to_string(i));
  PageHistory full;
  full.Update(Live(many, 60));
  std::vector<std::string> back, forward;
  for (int i = 35; i < 60; ++i) back.push_back(std::to_string(i));
  for (int i = 61; i < 86; ++i) forward.push_back(std::to_string(i));
  CHECK(full.BackJson() == J(back) && full.ForwardJson() == J(forward));
  PageHistory again;
  CHECK(again.Restore({{"back", full.BackJson()}, {"forward", full.ForwardJson()}}, ""));

  PageHistory big;  // by bytes: the nearest stay
  LiveHistory b;
  for (int i = 0; i < 9; ++i) b.items.push_back({U(std::string(8000, 'u') + std::to_string(i)), ""});
  b.index = 8;
  big.Update(b);
  const std::string json = big.BackJson();
  CHECK(json.size() <= pbh::kMaxHistoryJson && json.find("u7\"") != std::string::npos && json.find("u0\"") == std::string::npos);
}

void TestMalformedRestore() {
  const std::vector<std::string> bad = {"", "{}", "[\"https://x.test/\"]", "[\"javascript:1\",\"\"]", "[\"about:blank\",\"\"]", "[1,2]",
                                        "[" + std::string(pbh::kMaxHistoryJson, ' ') + "]"};
  for (const std::string& b : bad) {
    PageHistory h;
    CHECK_CTX(!h.Restore({{"back", J({"a"})}, {"forward", b}}, ""), b.substr(0, 40).c_str());
    CHECK_CTX(!h.CanBack(), "nothing taken from a malformed pair");
  }
  PageHistory none;
  CHECK(none.Restore({}, ""));
}

void TestSleepCheck() {
  CHECK(pbh::SleepScript(true, false).ends_with(")(true, false)") && pbh::SleepScript(false, true).ends_with(")(false, true)"));
  auto ok = pbh::CleanSleep("{\"input\":\"1\",\"media\":\"0\"}");
  CHECK(ok && *ok == (ArgMap{{"input", "1"}, {"media", "0"}}));
  for (const char* bad : {"", "null", "{}", "{\"input\":\"1\"}", "{\"input\":\"2\",\"media\":\"0\"}", "{\"input\":1,\"media\":\"0\"}",
                          "{\"input\":\"1\",\"media\":\"0\",\"x\":\"0\"}"}) {
    CHECK_CTX(!pbh::CleanSleep(bad), bad);
  }
}

}  // namespace

int main() {
  TestLiveOnly();
  TestSavedSteps();
  TestStepFromLiveMiddle();
  TestNewLinkDropsForward();
  TestAbandonedSteps();
  TestStepDuringAStep();
  TestStepBeforeTheFirstCommit();
  TestInPageChangeDuringAStep();
  TestSavedEntryEqualToTheShown();
  TestStepLeavesFormResults();
  TestWhatIsSaved();
  TestMalformedRestore();
  TestSleepCheck();
  return pbh_test::TestExit("page_sleep");
}
