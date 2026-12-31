// section_click.h: which of the person's inputs a click in Percolator's section came from (#1707).
#include "../src/section_click.h"

#include <cmath>
#include <string>

#include "test_main.h"

using pbh::SectionClick;
using pbh::SectionClicks;
using pbh::SectionInput;
using K = pbh::SectionInput::Kind;

namespace {

constexpr SectionClick kAt{false, 0.5, 0.25};
constexpr SectionClick kKey{true, 0, 0};

void Mouse(SectionClicks& s, const std::string& by, double now, double x = 0.5, double y = 0.25) {
  s.Input({K::MouseDown, x, y}, by, now);
  s.Input({K::LeftUp, x, y}, by, now);
}

std::string Take(SectionClicks& s, const SectionClick& c, double now) { return s.Take(c, now).value_or("no"); }

void TestMouse() {
  SectionClicks s;
  CHECK(Take(s, kAt, 0) == "no");
  Mouse(s, "7", 10);
  CHECK(Take(s, kAt, 10.002) == "7");
  CHECK(Take(s, kAt, 10.003) == "no");  // once
  Mouse(s, "8", 20);
  s.Input({K::Hover, 0.9, 0.9}, "9", 20.001);  // the person's pointer moves on
  s.Input({K::Hover, 0.9, 0.9}, "", 20.001);
  CHECK(Take(s, kAt, 21) == "8");
  Mouse(s, "8", 30);
  CHECK(Take(s, kAt, 31.001) == "no");  // too late
  Mouse(s, "8", 40, 0.52);
  CHECK(Take(s, kAt, 40) == "no");  // elsewhere
  Mouse(s, "8", 50, 0.505, 0.255);
  CHECK(Take(s, kAt, 50) == "8");  // rounding
  Mouse(s, "8", 60);
  CHECK(Take(s, {false, NAN, 0.25}, 60) == "no");
  Mouse(s, "8", 70);
  CHECK(Take(s, kKey, 70) == "no");  // a key click after a mouse input
  s.Input({K::MouseDown, 0.5, 0.25}, "8", 80);
  CHECK(Take(s, kAt, 80) == "no");  // no button went up: a click needs one
}

void TestAgents() {
  SectionClicks s;
  Mouse(s, "1", 10);
  s.AgentInput();
  CHECK(Take(s, kAt, 10) == "no");
  Mouse(s, "", 20);  // an unverified caller's
  CHECK(Take(s, kAt, 20) == "no");
  Mouse(s, "1", 30);
  Mouse(s, "", 30.1);
  CHECK(Take(s, kAt, 30.1) == "no");
  s.AgentInput();
  Mouse(s, "1", 40);  // the person's own click after an agent's
  CHECK(Take(s, kAt, 40) == "1");
  for (const char* m : {"Input.dispatchMouseEvent", "Input.dispatchKeyEvent", "DOM.focus"}) CHECK_CTX(pbh::IsAgentInput(m), m);
  for (const char* m : {"Runtime.evaluate", "Page.captureScreenshot", "Input", ""}) CHECK_CTX(!pbh::IsAgentInput(m), m);
}

void TestKeys() {
  SectionClicks s;
  s.Input({K::Tab}, "1", 10);
  s.Input({K::PressDown}, "2", 11);  // Return clicks on its way down
  CHECK(Take(s, kKey, 11) == "2");
  s.Input({K::PressDown}, "3", 12);
  s.Input({K::PressUp}, "4", 12.1);  // Space on its way up
  CHECK(Take(s, kKey, 12.1) == "4");
  s.Input({K::PressDown}, "5", 13);
  CHECK(Take(s, kAt, 13) == "no");  // a mouse click after a key
  s.Input({K::Other}, "6", 14);
  CHECK(Take(s, kKey, 14) == "no");
  // The agent put the focus on the button: no key of the person presses it, however many, until they move the focus.
  s.AgentInput();
  for (double now : {20.0, 21.0}) {
    s.Input({K::PressDown}, "7", now);
    CHECK(Take(s, kKey, now) == "no");
    s.Input({K::PressUp}, "7", now);
    CHECK(Take(s, kKey, now) == "no");
  }
  s.Input({K::Tab}, "7", 22);
  s.Input({K::PressDown}, "8", 23);
  CHECK(Take(s, kKey, 23) == "8");
}

void TestNames() {
  for (const char* ok : {"1", "0", "12345678901234567890"}) {
    pbh::ArgMap a{{"type", "key"}, {"by", ok}};
    std::string by;
    CHECK_CTX(pbh::TakeInputName(a, &by) && by == ok && a.size() == 1, ok);
  }
  for (const char* bad : {"", "-1", "1a", "123456789012345678901", " 1"}) {
    pbh::ArgMap a{{"by", bad}};
    std::string by = "x";
    CHECK_CTX(!pbh::TakeInputName(a, &by) && by.empty(), bad);
  }
  pbh::ArgMap none{{"type", "key"}};
  std::string by = "x";
  CHECK(pbh::TakeInputName(none, &by) && by.empty() && none.size() == 1);
}

}  // namespace

int main() {
  TestMouse();
  TestAgents();
  TestKeys();
  TestNames();
  return pbh_test::TestExit("section_click");
}
