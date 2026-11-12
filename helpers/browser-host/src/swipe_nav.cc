#include "swipe_nav.h"

#include <cmath>
#include <string_view>

namespace pbh {

SwipeNav SwipeNavigator::OnScroll(ScrollPhase phase, ScrollMomentum momentum, double dx, double dy, double now) {
  switch (phase) {
    case ScrollPhase::Begin:
      *this = SwipeNavigator();
      active_ = true;
      net_x_ = dx;
      net_y_ = dy;
      return SwipeNav::None;
    case ScrollPhase::Change:
      if (active_) {
        net_x_ += dx;
        net_y_ += dy;
      }
      return SwipeNav::None;
    case ScrollPhase::End:
      if (!active_) return SwipeNav::None;
      net_x_ += dx;
      net_y_ += dy;
      active_ = false;
      ended_ = true;
      end_time_ = now;
      return Decide();
    case ScrollPhase::Cancel:
      *this = SwipeNavigator();
      return SwipeNav::None;
    case ScrollPhase::None:  // momentum or a phase-less wheel: never part of a swipe
      if (momentum != ScrollMomentum::None && ended_) momentum_ = true;
      return SwipeNav::None;
  }
  return SwipeNav::None;
}

bool SwipeNavigator::Swallows(ScrollPhase phase, ScrollMomentum momentum) const {
  return swiped_ && phase == ScrollPhase::None && momentum != ScrollMomentum::None;
}

void SwipeNavigator::OnGestureAck(bool consumed) {
  // Ended undecided still counts: a late overscroll must not decide a gesture the page scrolled.
  if ((active_ || ended_) && consumed) consumed_ = true;
}

SwipeNav SwipeNavigator::OnOverscroll(double acc_x, double acc_y, int behavior_x, double now) {
  const bool late = ended_ && !momentum_ && now - end_time_ <= kLateOverscrollSeconds;
  if (!active_ && !late) return SwipeNav::None;
  if (acc_x == 0 || std::fabs(acc_x) <= std::fabs(acc_y)) return SwipeNav::None;
  if (behavior_x != kOverscrollBehaviorAuto) blocked_ = true;
  edge_ = acc_x < 0 ? SwipeNav::Back : SwipeNav::Forward;
  return late ? Decide() : SwipeNav::None;
}

SwipeNav SwipeNavigator::Decide() {
  if (consumed_ || blocked_ || edge_ == SwipeNav::None) return SwipeNav::None;
  const double travel = edge_ == SwipeNav::Back ? net_x_ : -net_x_;
  if (travel < kMinTravel || std::fabs(net_x_) <= 2 * std::fabs(net_y_)) return SwipeNav::None;
  const SwipeNav nav = edge_;
  *this = SwipeNavigator();  // one navigation per gesture
  swiped_ = true;
  return nav;
}

bool KnownOverscrollEncoding(std::string_view encoding) {
  return encoding ==
         "v24@0:8r^{DidOverscrollParams={Vector2dF=ff}{Vector2dF=ff}{Vector2dF=ff}{PointF=ff}{OverscrollBehavior=ii}i}16";
}

bool KnownGestureAckEncoding(std::string_view encoding) { return encoding == "v28@0:8r^v16B24"; }

}  // namespace pbh
