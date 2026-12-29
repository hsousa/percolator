#include "page_drag.h"

namespace pbh {

const char* DragCallType(DragCall::Kind kind) {
  switch (kind) {
    case DragCall::Kind::Enter: return "dragEnter";
    case DragCall::Kind::Over: return "dragOver";
    case DragCall::Kind::Drop: return "drop";
    case DragCall::Kind::Cancel: return "dragCancel";
  }
  return "dragCancel";
}

void PageDrag::Push(DragCall::Kind kind) {
  DragCall call{kind, x_, y_, modifiers_};
  if (kind == DragCall::Kind::Over && !queue_.empty() && queue_.back().kind == kind) {
    queue_.back() = call;
  } else {
    queue_.push_back(call);
  }
}

bool PageDrag::Pointer(DragPhase phase, double x, double y, int modifiers) {
  if (phase == DragPhase::Down) {
    Cancel();  // its up was lost
    pressed_ = true;
  }
  x_ = x;
  y_ = y;
  modifiers_ = modifiers;
  if (phase == DragPhase::Up) pressed_ = false;
  if (!active_) return false;
  Push(DragCall::Kind::Over);
  if (phase == DragPhase::Up) {
    Push(DragCall::Kind::Drop);
    active_ = false;
  }
  return true;
}

void PageDrag::Started() {
  if (active_) return;
  active_ = true;
  Push(DragCall::Kind::Enter);
  Push(DragCall::Kind::Over);
  if (pressed_) return;
  Push(DragCall::Kind::Drop);
  active_ = false;
}

bool PageDrag::Cancel() {
  if (!active_) return false;
  Push(DragCall::Kind::Cancel);
  active_ = false;
  return true;
}

void PageDrag::Reset() {
  queue_.clear();
  active_ = false;
}

std::optional<DragCall> PageDrag::Next() {
  if (in_flight_ || queue_.empty()) return std::nullopt;
  DragCall call = queue_.front();
  queue_.pop_front();
  in_flight_ = true;
  return call;
}

}  // namespace pbh
