// page_drag.h (drags run inside the page) and page_find.h (find in page).
#include "../src/page_drag.h"
#include "../src/page_find.h"

#include <string>

#include "test_main.h"

using pbh::DragPhase;
using pbh::FindState;
using pbh::PageDrag;

namespace {

// Every call that goes out, each answered before the next: "Enter 1,2 ...".
std::string Drain(PageDrag& d) {
  std::string out;
  while (std::optional<pbh::DragCall> c = d.Next()) {
    out += (out.empty() ? "" : " ") + std::string(pbh::DragCallType(c->kind)) + ":" +
           std::to_string(static_cast<int>(c->x)) + "," + std::to_string(static_cast<int>(c->y));
    d.Done();
  }
  return out;
}

void TestDragAndDrop() {
  PageDrag d;
  CHECK(!d.Pointer(DragPhase::Down, 1, 1, 0) && !d.Pointer(DragPhase::Move, 5, 5, 0));
  CHECK(Drain(d).empty());
  d.Started();
  CHECK(d.active() && Drain(d) == "dragEnter:5,5 dragOver:5,5");
  CHECK(d.Pointer(DragPhase::Move, 9, 9, 0) && d.Pointer(DragPhase::Up, 10, 12, 0));
  CHECK(!d.active() && Drain(d) == "dragOver:10,12 drop:10,12");
  CHECK(!d.Pointer(DragPhase::Down, 1, 1, 0) && !d.Pointer(DragPhase::Up, 1, 1, 0) && Drain(d).empty());
}

// The button went up before Chromium handed the drag over.
void TestFlick() {
  PageDrag d;
  d.Pointer(DragPhase::Down, 1, 1, 0);
  CHECK(!d.Pointer(DragPhase::Up, 7, 8, 0));
  d.Started();
  CHECK(!d.active() && Drain(d) == "dragEnter:7,8 dragOver:7,8 drop:7,8");
}

void TestOneCallAtATime() {
  PageDrag d;
  d.Pointer(DragPhase::Down, 1, 1, 0);
  d.Started();
  CHECK(d.Next()->kind == pbh::DragCall::Kind::Enter && !d.Next());
  for (int i = 2; i < 50; i++) d.Pointer(DragPhase::Move, i, i, 4);
  CHECK(!d.Next());
  d.Done();
  std::optional<pbh::DragCall> c = d.Next();
  CHECK(c && c->kind == pbh::DragCall::Kind::Over && c->x == 49 && c->modifiers == 4);
  d.Done();
  CHECK(!d.Next());
}

void TestEnds() {
  PageDrag d;
  CHECK(!d.Cancel());
  d.Pointer(DragPhase::Down, 1, 1, 0);
  d.Started();
  Drain(d);
  CHECK(d.Cancel() && !d.Cancel() && Drain(d) == "dragCancel:1,1");
  CHECK(!d.Pointer(DragPhase::Up, 2, 2, 0));
  // A lost button up: the next press ends the old drag and is the page's.
  d.Pointer(DragPhase::Down, 1, 1, 0);
  d.Started();
  Drain(d);
  CHECK(!d.Pointer(DragPhase::Down, 3, 3, 0) && !d.active() && Drain(d) == "dragCancel:1,1");
  // The page went away with a call on its way.
  d.Started();
  CHECK(d.Next().has_value());
  d.Reset();
  CHECK(!d.active() && !d.Next());
  d.Done();
  CHECK(!d.Next());
}

void TestFindArgs() {
  auto a = pbh::ParseFind({{"text", "é b"}});
  CHECK(a && a->text == "é b" && a->forward);
  CHECK(!pbh::ParseFind({{"text", "a"}, {"back", "true"}})->forward);
  CHECK(pbh::ParseFind({{"text", ""}}).has_value());
  CHECK(pbh::ParseFind({{"text", std::string(pbh::kMaxFindText, 'a')}}).has_value());
  for (const pbh::ArgMap& bad : {pbh::ArgMap{}, {{"back", "true"}}, {{"text", "a"}, {"back", "false"}}, {{"text", "a"}, {"x", "1"}},
                                 {{"text", "\xff"}}, {{"text", std::string(pbh::kMaxFindText + 1, 'a')}}}) {
    CHECK(!pbh::ParseFind(bad));
  }
}

void TestFindState() {
  using Then = FindState::Then;
  FindState f;
  CHECK(f.Report(3, 1, true) == Then::Wait);  // nothing searched
  CHECK(!f.Start("a"));
  CHECK(f.Report(1, -1, false) == Then::Wait);
  CHECK(f.Report(3, 0, true) == Then::Step && f.Report(3, 0, true) == Then::Wait);  // asks once
  CHECK(f.Report(-1, 1, true) == Then::Answer && f.shown().count == 3 && f.shown().active == 1);
  CHECK(f.Start("a") && f.shown().count == 3);
  CHECK(f.Report(3, 0, true) == Then::Wait);  // a step's own late count
  CHECK(f.Report(3, 2, true) == Then::Answer && f.shown().active == 2);
  CHECK(!f.Start("b") && f.shown().count == 0);
  CHECK(f.Report(0, 0, true) == Then::Answer);
  f.Stop();
  CHECK(!f.Start("b"));
}

}  // namespace

int main() {
  TestDragAndDrop();
  TestFlick();
  TestOneCallAtATime();
  TestEnds();
  TestFindArgs();
  TestFindState();
  return pbh_test::TestExit("page_input");
}
