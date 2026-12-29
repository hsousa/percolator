// A drag that starts in the page (an image, a link, selected text, a `draggable` element), run by the host. Chromium
// would start a system drag from the invisible tab window: this app is never active, so the drag never follows the
// pointer and its picture stays on the screen. The host asks for the drag instead (CDP Input.setInterceptDrags ->
// Input.dragIntercepted) and turns the pointer input that follows into Input.dispatchDragEvent calls, so it moves and
// drops inside the page: local and remote input alike. Pure; the caller sends the calls.
//
// Calls go out one at a time (Next ... Done): each hit-tests and round-trips to the renderer, and a drop only works at
// the place the drag last moved over. Moves waiting for their turn replace each other.
#pragma once

#include <deque>
#include <optional>

namespace pbh {

enum class DragPhase { Down, Move, Up };  // of the left button; Move = with the button held

struct DragCall {
  enum class Kind { Enter, Over, Drop, Cancel } kind = Kind::Over;
  double x = 0, y = 0;  // CSS px
  int modifiers = 0;    // CDP bitmask
};

const char* DragCallType(DragCall::Kind kind);  // Input.dispatchDragEvent `type`

class PageDrag {
 public:
  // Pointer input about to go to the page. true: the drag took it, the page must not get it.
  bool Pointer(DragPhase phase, double x, double y, int modifiers);
  // Chromium handed over a drag. The button may be up already (a flick): then it drops where the pointer is.
  void Started();
  // Ends a drag without a drop (Escape, a moving pointer with no button held, the viewer left). false: none runs.
  bool Cancel();
  // The page is gone (navigation, crash): nothing left to tell it.
  void Reset();

  bool active() const { return active_; }
  // The call to send now, if any; Done() when its reply came (also a failed one).
  std::optional<DragCall> Next();
  void Done() { in_flight_ = false; }

 private:
  void Push(DragCall::Kind kind);

  bool pressed_ = false, active_ = false, in_flight_ = false;
  double x_ = 0, y_ = 0;
  int modifiers_ = 0;
  std::deque<DragCall> queue_;
};

}  // namespace pbh
