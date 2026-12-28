#include "event_limiter.h"

#include <algorithm>

namespace pbh {

std::optional<EventLimiter::Rule> EventLimiter::RuleFor(const std::string& event) {
  if (event == "dialog" || event == "popup" || event == "menu" || event == "file" || event == "permission") {
    return Rule{5, 1, false};
  }
  if (event == "nav.blocked") return Rule{10, 2, false};
  if (event == "cdp") return Rule{1000, 500, false};
  if (event == "text" || event == "cursor" || event == "status") return Rule{30, 30, true};
  if (event == "title" || event == "url" || event == "favicon") return Rule{10, 5, true};
  if (event == "history") return Rule{5, 1, true};
  if (event == "loading") return Rule{20, 10, true};
  return std::nullopt;
}

void EventLimiter::Refill(Bucket& b, const Rule& r, double now) {
  if (!b.started) {
    b.started = true;
    b.tokens = r.burst;
    b.last = now;
    return;
  }
  if (now > b.last) {
    b.tokens = std::min(r.burst, b.tokens + (now - b.last) * r.per_sec);
    b.last = now;
  }
}

bool EventLimiter::RefusedButHeld(const std::string& event) {
  std::optional<Rule> rule = RuleFor(event);
  return rule && rule->coalesce;
}

bool EventLimiter::Offer(const std::string& event, const std::string& tab, const Data& data, double now) {
  std::optional<Rule> rule = RuleFor(event);
  if (!rule || tab.empty()) return true;
  Bucket& b = buckets_[{tab, event}];
  Refill(b, *rule, now);
  if (b.held) {  // keep order: never send a newer state before the held one
    b.data = data;
    return false;
  }
  if (b.tokens >= 1) {
    b.tokens -= 1;
    return true;
  }
  if (rule->coalesce) {
    b.held = true;
    b.data = data;
    return false;
  }
  drops_[tab].count++;
  dropped_total_++;
  return false;
}

std::vector<EventLimiter::Out> EventLimiter::TakeDue(double now) {
  std::vector<Out> out;
  for (auto& [key, b] : buckets_) {
    if (!b.held) continue;
    Refill(b, *RuleFor(key.second), now);
    if (b.tokens < 1) continue;
    b.tokens -= 1;
    b.held = false;
    out.push_back({key.second, key.first, std::move(b.data)});
    b.data.clear();
  }
  for (auto& [tab, d] : drops_) {
    if (d.count == 0 || now - d.last_report < 1.0) continue;
    out.push_back({"events.dropped", tab, {{"count", std::to_string(d.count)}, {"reason", "rate"}}});
    d.count = 0;
    d.last_report = now;
  }
  return out;
}

double EventLimiter::NextDue(double now) const {
  double best = -1;
  auto consider = [&best](double wait) {
    wait = std::max(0.0, wait);
    if (best < 0 || wait < best) best = wait;
  };
  for (const auto& [key, b] : buckets_) {
    if (!b.held) continue;
    Rule r = *RuleFor(key.second);
    double tokens = std::min(r.burst, b.tokens + std::max(0.0, now - b.last) * r.per_sec);
    consider((1 - tokens) / r.per_sec);
  }
  for (const auto& [tab, d] : drops_) {
    if (d.count) consider(d.last_report + 1.0 - now);
  }
  return best;
}

void EventLimiter::ForgetTab(const std::string& tab) {
  for (auto it = buckets_.begin(); it != buckets_.end();) {
    it = it->first.first == tab ? buckets_.erase(it) : std::next(it);
  }
  drops_.erase(tab);
}

}  // namespace pbh
