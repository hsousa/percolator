#include "page_history.h"

#include <algorithm>
#include <iterator>
#include <utility>

#include "page_rules.h"
#include "protocol.h"

namespace pbh {

namespace {

bool Saveable(const HistoryItem& i) {
  const bool page = IsHttpScheme(i.url) || i.url.rfind("file:///", 0) == 0;
  return !i.post && page && i.url.size() <= kMaxHistoryUrl;
}

// Saved form of `items` (oldest first), keeping the `max` nearest to the shown page (the end when `near_end`). Repeats of
// the neighbour nearer to the page, or of the page itself (`shown`), go: loading the shown address again is a reload.
std::string Json(const std::vector<HistoryItem>& items, bool near_end, size_t max, const std::string& shown) {
  std::vector<HistoryItem> near = items;
  if (near_end) std::reverse(near.begin(), near.end());  // nearest first
  std::vector<std::string> parts;
  std::string last = shown;
  size_t bytes = 2;
  for (const HistoryItem& i : near) {
    if (parts.size() == max) break;
    if (!Saveable(i) || i.url == last) continue;
    std::string part = JsonQuote(i.url) + "," + JsonQuote(Clip(i.title, kMaxHistoryTitle));
    if (bytes + part.size() + 1 > kMaxHistoryJson) break;
    bytes += part.size() + 1;
    parts.push_back(std::move(part));
    last = i.url;
  }
  if (near_end) std::reverse(parts.begin(), parts.end());
  std::string out = "[";
  for (const std::string& p : parts) {
    if (out.size() > 1) out += ",";
    out += p;
  }
  return out + "]";
}

bool Parse(const ArgMap& args, const char* key, std::vector<HistoryItem>* out) {
  auto it = args.find(key);
  if (it == args.end()) return true;
  std::vector<std::string> flat;
  if (it->second.size() > kMaxHistoryJson) return false;
  if (!ParseStringArray(it->second, kMaxHistoryEntries * 2, kMaxHistoryUrl, &flat) || flat.size() % 2 != 0) return false;
  for (size_t i = 0; i < flat.size(); i += 2) {
    HistoryItem item{flat[i], flat[i + 1]};
    if (!Saveable(item)) return false;
    out->push_back(std::move(item));
  }
  return true;
}

// Whether a step into `saved` gets anywhere: loading the shown address again is only a reload.
bool Reaches(const std::vector<HistoryItem>& saved, const std::string& shown) {
  return std::any_of(saved.begin(), saved.end(), [&](const HistoryItem& i) { return i.url != shown; });
}

void KeepSaveable(std::vector<HistoryItem>* items) {
  std::erase_if(*items, [](const HistoryItem& i) { return !Saveable(i); });
}

using Diff = std::vector<HistoryItem>::difference_type;

}  // namespace

bool PageHistory::Restore(const ArgMap& args, const std::string& shown) {
  std::vector<HistoryItem> back, forward;
  if (!Parse(args, "back", &back) || !Parse(args, "forward", &forward)) return false;
  back_ = std::move(back);
  forward_ = std::move(forward);
  live_ = {{{shown, ""}}, 0};
  loading_first_ = true;
  return true;
}

bool PageHistory::CanBack() const { return live_.index > 0 || Reaches(back_, Shown()); }
bool PageHistory::CanForward() const { return live_.index + 1 < live_.items.size() || Reaches(forward_, Shown()); }

std::string PageHistory::Shown() const { return live_.items.empty() ? "" : live_.items[live_.index].url; }

std::vector<HistoryItem> PageHistory::Before() const {
  std::vector<HistoryItem> out = back_;
  const size_t n = std::min(live_.index, live_.items.size());
  out.insert(out.end(), live_.items.begin(), live_.items.begin() + static_cast<Diff>(n));
  return out;
}

std::vector<HistoryItem> PageHistory::After() const {
  std::vector<HistoryItem> out;
  if (live_.index + 1 < live_.items.size()) {
    out.assign(live_.items.begin() + static_cast<Diff>(live_.index + 1), live_.items.end());
  }
  out.insert(out.end(), forward_.begin(), forward_.end());
  return out;
}

bool PageHistory::Update(LiveHistory live) {
  if (live.items.empty()) return false;
  live.index = std::min(live.index, live.items.size() - 1);
  if (loading_first_) {
    // Chromium lists a blank placeholder until its first page commits.
    const std::string& url = live.items[live.index].url;
    if (url.empty() || url == "about:blank") return false;
    loading_first_ = false;
  }
  if (state_ == State::Pruning) {
    // Until the prune answers, the list still starts with the page that was left: only the shown one counts.
    live_ = {{live.items[live.index]}, 0};
    return false;
  }
  if (state_ == State::Stepping) {
    if (!committed_) {
      live_ = std::move(live);
      return false;
    }
    const bool alone = live.items.size() == 1;
    back_ = std::move(next_back_);
    forward_ = std::move(next_forward_);
    live_ = {{live.items[live.index]}, 0};
    state_ = alone ? State::Idle : State::Pruning;
    return !alone;
  }
  live_ = std::move(live);
  // Saved forward entries follow a live list of one page. A second page = a new link was opened: they go, as in any
  // browser.
  if (live_.items.size() > 1) forward_.clear();
  return false;
}

void PageHistory::Pruned(bool ok) {
  if (state_ != State::Pruning) return;
  state_ = State::Idle;
  if (ok) return;
  // Chromium kept its list, which the saved entries no longer fit.
  back_.clear();
  forward_.clear();
}

PageHistory::Step PageHistory::Go(bool back) {
  if (state_ == State::Pruning) return {};
  std::vector<HistoryItem> before, after;
  std::string shown;
  if (state_ == State::Stepping) {
    before = next_back_;
    after = next_forward_;
    shown = target_;
  } else {
    if (back ? live_.index > 0 : live_.index + 1 < live_.items.size()) return {Step::Kind::Native, {}};
    before = Before();
    after = After();
    shown = Shown();
  }
  std::vector<HistoryItem>& from = back ? before : after;
  std::vector<HistoryItem>& to = back ? after : before;
  if (!Reaches(from, shown)) return {};
  // The page left goes to the other side; a form's result and other pages that can't load again go for good.
  HistoryItem left{shown, ""};
  if (state_ != State::Stepping && !live_.items.empty()) left = live_.items[live_.index];
  if (state_ == State::Stepping) left.title = target_title_;
  to.insert(back ? to.begin() : to.end(), left);
  auto take = [&] {
    HistoryItem item = back ? from.back() : from.front();
    from.erase(back ? std::prev(from.end()) : from.begin());
    return item;
  };
  if (state_ != State::Stepping) replaced_.clear();
  if (state_ == State::Stepping ? !started_ : loading_first_) replaced_.push_back(shown);
  HistoryItem target = take();
  while (target.url == shown) target = take();
  KeepSaveable(&before);
  KeepSaveable(&after);
  next_back_ = std::move(before);
  next_forward_ = std::move(after);
  target_ = target.url;
  target_title_ = target.title;
  started_ = committed_ = false;
  state_ = State::Stepping;
  return {Step::Kind::Load, target_};
}

void PageHistory::Started(const std::string& url) {
  if (url == target_) {
    started_ = true;
    return;
  }
  auto late = std::find(replaced_.begin(), replaced_.end(), url);
  if (late == replaced_.end()) return Cancel();
  replaced_.erase(late);
}

void PageHistory::Committed() {
  if (state_ == State::Stepping && started_) committed_ = true;
}

void PageHistory::Refused(const std::string& url) {
  if (url == target_) Cancel();
}

void PageHistory::Cancel() {
  if (state_ == State::Stepping) state_ = State::Idle;
}

std::string PageHistory::BackJson() const {
  const size_t forward = std::min(After().size(), kMaxHistoryForward);
  return Json(Before(), true, kMaxHistoryEntries - forward, Shown());
}

std::string PageHistory::ForwardJson() const {
  return Json(After(), false, kMaxHistoryForward, Shown());
}

}  // namespace pbh
