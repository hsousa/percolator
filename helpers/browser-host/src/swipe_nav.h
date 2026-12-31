// Two-finger history swipe (#374). Alloy tabs have no Chrome `Browser`, so Chromium's own HistorySwiper never
// navigates (it also needs real NSTouch streams the replayed scroll events don't carry). The host decides instead, from
// the scroll gestures it replays plus what the renderer reports back for them (tab.mm hooks on RenderWidgetHostViewCocoa):
// gesture scroll acks (consumed or not) and overscroll (accumulated, with the page's overscroll-behavior-x).
//
// A gesture (phase begin ... end) navigates when, as in stock Chrome with scroll latching:
//   - nothing in it was consumed (a page or box that scrolled first keeps the gesture, even once at its edge; acks
//     are not told apart by event, so a consumed ack of the previous gesture landing just after a begin also blocks:
//     a missed swipe, never a wrong navigation),
//   - the renderer reported horizontal overscroll (|x| > |y|) with overscroll-behavior-x auto (none/contain: never),
//   - the fingers travelled at least kMinTravel net pane points in the overscroll's direction, mostly sideways
//     (|net x| > 2 |net y|),
// decided when the fingers lift (phase end). Overscroll at the left edge (x < 0: content dragged right, natural
// scrolling) = back, right edge = forward. Overscroll reported up to kLateOverscrollSeconds after the end still decides
// (a quick flick can end before the renderer answers), unless momentum already went to the page. Cancel, momentum and
// phase-less (mouse wheel) events never do.
//
// Chromium stretches a page pushed past its side edge (rubber band): the whole page jumps as the fingers start and back as
// they lift, a flash under every swipe. So it never hears of a sideways gesture the page doesn't scroll (`Route`):
//   - Probe: a gesture starting sideways goes on with kProbeStep points at most, too little to move the page but answered
//     like any scroll; the rest is held.
//   - Pass: the page scrolls it (consumed), its overscroll-behavior-x is not auto, it started up or down, or no answer came
//     in kProbeSeconds. Everything goes on, what was held with the next event.
//   - Track: the renderer reported overscroll. Nothing more is replayed but the end. Turning back past where it started,
//     or up or down, hands the gesture back (Pass), so a box at its edge still scrolls the other way.
// `Progress` = how far a tracked gesture is, for the viewer's indicator.
//
// A tracked gesture's momentum events are swallowed (`Swallows`, the caller never replays them: they would stretch the
// page, or scroll the one navigated to), as Chrome's HistorySwiper eats them.
#pragma once

#include <string_view>

#include "input_policy.h"

namespace pbh {

enum class SwipeNav { None, Back, Forward };

// cc::OverscrollBehavior::Type as DidOverscrollParams carries it (measured CEF 156: default 1, `none` 0).
inline constexpr int kOverscrollBehaviorAuto = 1;

// What to do with a scroll event: when `held_dx`/`held_dy` are not 0, replay a change with them first; then, if `send`,
// the event with `dx`/`dy` in place of its own deltas.
struct SwipeReplay {
  bool send = true;
  double dx = 0, dy = 0;
  double held_dx = 0, held_dy = 0;
  SwipeNav nav = SwipeNav::None;
};

struct SwipeProgress {
  SwipeNav nav = SwipeNav::None;  // None: no swipe under way
  double progress = 0;            // 1 = lifting the fingers now navigates
};

class SwipeNavigator {
 public:
  static constexpr double kMinTravel = 150;
  static constexpr double kLateOverscrollSeconds = 0.3;
  static constexpr double kProbeStep = 1;
  static constexpr double kProbeSeconds = 0.05;

  // A scroll event about to be replayed that must not be (a tracked gesture's momentum): then skip OnScroll too.
  bool Swallows(ScrollPhase phase, ScrollMomentum momentum) const;
  // A scroll event of the viewer (pane points, NSEvent scrollingDelta sign); `now` in seconds (any monotonic clock).
  SwipeReplay OnScroll(ScrollPhase phase, ScrollMomentum momentum, double dx, double dy, double now);
  // The renderer's ack of a gesture scroll event.
  void OnGestureAck(bool consumed);
  // The renderer's overscroll report (accumulated x/y, overscroll-behavior-x).
  SwipeNav OnOverscroll(double acc_x, double acc_y, int behavior_x, double now);
  SwipeProgress Progress() const;

 private:
  enum class Route { Pass, Probe, Track };

  SwipeReplay Move(double dx, double dy, double now);
  SwipeReplay Release();
  double Travel(double x) const { return edge_ == SwipeNav::Back ? x : -x; }
  bool Navigates() const;
  SwipeNav Decide();

  bool active_ = false;  // between begin and end
  bool ended_ = false;   // ended undecided: a late overscroll may still decide
  double end_time_ = 0;
  double net_x_ = 0, net_y_ = 0;
  Route route_ = Route::Pass;
  bool moved_ = false;  // the gesture's first movement picked its route
  double probe_time_ = 0;
  double held_x_ = 0, held_y_ = 0;  // moved, not replayed
  bool consumed_ = false;
  bool blocked_ = false;  // overscroll-behavior-x not auto
  SwipeNav edge_ = SwipeNav::None;
  bool momentum_ = false;  // momentum replayed since the end: no late decision
  bool swallow_ = false;   // tracked or decided: swallow momentum until the next gesture
};

// The ObjC type encodings tab.mm hooks, as measured on CEF 156. Any other = Chromium changed the struct or signature:
// the hooks are not installed (swipe off, logged), never read by a guessed layout.
bool KnownOverscrollEncoding(std::string_view encoding);
bool KnownGestureAckEncoding(std::string_view encoding);

}  // namespace pbh
