#include "swipe_nav.h"

#include <algorithm>
#include <cmath>
#include <string_view>

namespace pbh {

SwipeReplay SwipeNavigator::OnScroll(ScrollPhase phase, ScrollMomentum momentum, double dx, double dy, double now) {
  switch (phase) {
    case ScrollPhase::Begin: {
      *this = SwipeNavigator();
      active_ = true;
      SwipeReplay begin = Move(dx, dy, now);
      begin.send = true;
      return begin;
    }
    case ScrollPhase::Change:
      if (active_) return Move(dx, dy, now);
      break;
    case ScrollPhase::End: {
      if (!active_) break;
      net_x_ += dx;
      net_y_ += dy;
      SwipeReplay end{.dx = dx, .dy = dy};
      if (route_ == Route::Track) {
        end.dx = end.dy = 0;
        swallow_ = true;
      } else {
        end.held_dx = held_x_;
        end.held_dy = held_y_;
      }
      held_x_ = held_y_ = 0;
      route_ = Route::Pass;
      active_ = false;
      ended_ = true;
      end_time_ = now;
      end.nav = Decide();
      return end;
    }
    case ScrollPhase::Cancel:
      *this = SwipeNavigator();
      break;
    case ScrollPhase::None:  // momentum or a phase-less wheel: never part of a swipe
      if (momentum != ScrollMomentum::None && ended_) momentum_ = true;
      break;
  }
  return {.dx = dx, .dy = dy};
}

SwipeReplay SwipeNavigator::Move(double dx, double dy, double now) {
  net_x_ += dx;
  net_y_ += dy;
  if (!moved_ && (dx != 0 || dy != 0)) {
    moved_ = true;
    if (std::fabs(dx) > std::fabs(dy)) {
      route_ = Route::Probe;
      probe_time_ = now;
      const double part = std::min(1.0, kProbeStep / std::fabs(dx));
      held_x_ = dx - dx * part;
      held_y_ = dy - dy * part;
      return {.dx = dx * part, .dy = dy * part};
    }
  }
  held_x_ += dx;
  held_y_ += dy;
  if (route_ == Route::Probe && now - probe_time_ > kProbeSeconds) route_ = Route::Pass;
  if (route_ == Route::Track) {
    if (std::fabs(held_y_) > std::fabs(held_x_)) {
      held_x_ = 0;  // never a jump sideways
      route_ = Route::Pass;
    } else if (Travel(held_x_) < 0) {
      route_ = Route::Pass;
    }
  }
  return route_ == Route::Pass ? Release() : SwipeReplay{.send = false};
}

SwipeReplay SwipeNavigator::Release() {
  SwipeReplay all{.dx = held_x_, .dy = held_y_};
  held_x_ = held_y_ = 0;
  return all;
}

bool SwipeNavigator::Swallows(ScrollPhase phase, ScrollMomentum momentum) const {
  return swallow_ && phase == ScrollPhase::None && momentum != ScrollMomentum::None;
}

void SwipeNavigator::OnGestureAck(bool consumed) {
  // Ended undecided still counts: a late overscroll must not decide a gesture the page scrolled.
  if (!(active_ || ended_) || !consumed) return;
  consumed_ = true;
  route_ = Route::Pass;
}

SwipeNav SwipeNavigator::OnOverscroll(double acc_x, double acc_y, int behavior_x, double now) {
  const bool late = ended_ && !momentum_ && now - end_time_ <= kLateOverscrollSeconds;
  if (!active_ && !late) return SwipeNav::None;
  if (acc_x == 0 || std::fabs(acc_x) <= std::fabs(acc_y)) return SwipeNav::None;
  if (behavior_x != kOverscrollBehaviorAuto) blocked_ = true;
  edge_ = acc_x < 0 ? SwipeNav::Back : SwipeNav::Forward;
  if (late) return Decide();
  if (blocked_ || consumed_) {
    route_ = Route::Pass;
  } else if (std::fabs(net_x_) > std::fabs(net_y_)) {
    route_ = Route::Track;
  }
  return SwipeNav::None;
}

SwipeProgress SwipeNavigator::Progress() const {
  if (!active_ || route_ != Route::Track) return {};
  if (Navigates()) return {edge_, 1};
  // Far enough but not sideways enough: not there yet.
  return {edge_, std::clamp(Travel(net_x_) / kMinTravel, 0.0, 0.99)};
}

bool SwipeNavigator::Navigates() const {
  if (consumed_ || blocked_ || edge_ == SwipeNav::None) return false;
  return Travel(net_x_) >= kMinTravel && std::fabs(net_x_) > 2 * std::fabs(net_y_);
}

SwipeNav SwipeNavigator::Decide() {
  if (!Navigates()) return SwipeNav::None;
  const SwipeNav nav = edge_;
  *this = SwipeNavigator();  // one navigation per gesture
  swallow_ = true;
  return nav;
}

bool KnownOverscrollEncoding(std::string_view encoding) {
  return encoding ==
         "v24@0:8r^{DidOverscrollParams={Vector2dF=ff}{Vector2dF=ff}{Vector2dF=ff}{PointF=ff}{OverscrollBehavior=ii}i}16";
}

bool KnownGestureAckEncoding(std::string_view encoding) { return encoding == "v28@0:8r^v16B24"; }

}  // namespace pbh
