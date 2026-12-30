#include "media_channel.h"

#include <algorithm>
#include <bit>
#include <charconv>
#include <cmath>
#include <system_error>

#include "args.h"

namespace pbh {

namespace {

void PutBe(std::string* s, uint64_t v, int bytes) {
  for (int i = bytes - 1; i >= 0; i--) s->push_back(static_cast<char>((v >> (8 * i)) & 0xff));
}

// Reads `bytes` big-endian bytes at *pos; false when fewer remain.
bool GetBe(std::string_view in, size_t* pos, int bytes, uint64_t* out) {
  size_t n = static_cast<size_t>(bytes);
  if (in.size() - *pos < n) return false;
  uint64_t v = 0;
  for (size_t i = 0; i < n; i++) v = (v << 8) | static_cast<unsigned char>(in[*pos + i]);
  *pos += n;
  *out = v;
  return true;
}

size_t PayloadLimit(uint8_t flags) { return flags & kMediaStill ? kMaxStillPayload : kMaxMediaPayload; }

bool SidArg(const ArgMap& args, std::string* out) {
  auto it = args.find("sid");
  if (it == args.end() || !IsValidSid(it->second)) return false;
  *out = it->second;
  return true;
}

// Required number in [lo, hi].
bool RangeArg(const ArgMap& args, const char* key, double lo, double hi, double* out) {
  bool present = false;
  return NumArg(args, key, out, &present) && present && *out >= lo && *out <= hi;
}

// "a,b,c": 1...kMaxLtrTokens decimal u64 >= 1, nothing else (no sign, space, empty piece).
bool TokensArg(const std::string& v, std::vector<uint64_t>* out) {
  std::vector<uint64_t> tokens;
  size_t start = 0;
  for (;;) {
    size_t comma = v.find(',', start);
    size_t end = comma == std::string::npos ? v.size() : comma;
    if (end == start || tokens.size() == kMaxLtrTokens) return false;
    uint64_t t = 0;
    auto [ptr, ec] = std::from_chars(v.data() + start, v.data() + end, t);
    if (ec != std::errc() || ptr != v.data() + end || t == 0) return false;
    tokens.push_back(t);
    if (comma == std::string::npos) break;
    start = comma + 1;
  }
  *out = std::move(tokens);
  return true;
}

}  // namespace

std::optional<std::pair<int, int>> PngSize(std::string_view png) {
  constexpr std::string_view kHead("\x89PNG\r\n\x1a\n\0\0\0\rIHDR", 16);
  uint64_t w = 0, h = 0;
  size_t pos = kHead.size();
  if (png.substr(0, pos) != kHead || !GetBe(png, &pos, 4, &w) || !GetBe(png, &pos, 4, &h)) return std::nullopt;
  if (w == 0 || h == 0 || w > 65535 || h > 65535) return std::nullopt;
  return std::pair<int, int>(static_cast<int>(w), static_cast<int>(h));
}

bool DropGuard::Encoded(bool dropped, double bitrate, int pixels) {
  recent_ = (recent_ << 1 | (dropped ? 1u : 0u)) & ((1u << kWindow) - 1);
  if (std::popcount(recent_) < (rested_ > 0 ? kDropsAgain : kDrops) || pixels <= kMinPixels) return false;
  recent_ = 0;
  // Always clearly smaller: the page is harder than the measured one if it drops at that size too.
  cap_ = rested_ > 0 ? rested_ : std::max(kMinPixels, static_cast<int>(std::min(bitrate / kBitsPerPixel, pixels * 0.7)));
  if (rested_ == 0) at_ = bitrate;
  rested_ = 0;
  return true;
}

bool DropGuard::Rate(double bitrate, int full) {
  if ((cap_ == 0 && rested_ == 0) || bitrate < 2 * at_) return false;
  recent_ = 0;
  rested_ = 0;
  if (cap_ == 0) return false;
  const int before = cap_;
  const double wanted = std::min(cap_ * (bitrate / at_), bitrate / kBitsPerPixel);
  at_ = bitrate;
  cap_ = wanted >= full ? 0 : std::max(cap_, static_cast<int>(wanted));
  return cap_ != before;
}

bool DropGuard::Rest() {
  if (cap_ == 0) return false;
  rested_ = cap_;
  cap_ = 0;
  recent_ = 0;
  return true;
}

double SettleBitrate(double bitrate) { return std::max(bitrate, std::min(bitrate * 4, kMaxSettleBitrate)); }

void StillPacer::Changed(double now) {
  if (!captured_) return;
  delay_ = now - *captured_ < kStillWorth ? std::min(delay_ * 2, kMaxStillDelay) : kStillDelay;
  captured_.reset();
}

bool IsValidSid(std::string_view sid) {
  if (sid.empty() || sid.size() > kMaxSidLength) return false;
  for (char c : sid) {
    bool ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-';
    if (!ok) return false;
  }
  return true;
}

std::optional<std::string> EncodeMediaRecord(const MediaRecord& r, std::string_view payload) {
  if (!IsValidSid(r.sid) || payload.size() > PayloadLimit(r.flags)) return std::nullopt;
  bool crop = (r.flags & kMediaCrop) != 0, content = (r.flags & kMediaContent) != 0;
  size_t len = 1 + r.sid.size() + 1 + 8 + 2 + 2 + 8 + (crop ? 8 : 0) + (content ? 4 : 0) + payload.size();
  std::string out;
  out.reserve(4 + len);
  PutBe(&out, len, 4);
  out.push_back(static_cast<char>(r.sid.size()));
  out += r.sid;
  out.push_back(static_cast<char>(r.flags));
  PutBe(&out, r.pts_us, 8);
  PutBe(&out, r.w, 2);
  PutBe(&out, r.h, 2);
  PutBe(&out, r.ltr, 8);
  if (crop) {
    for (uint16_t c : r.crop) PutBe(&out, c, 2);
  }
  if (content) PutBe(&out, r.content, 4);
  out.append(payload);
  return out;
}

bool DecodeMediaRecord(std::string_view bytes, MediaRecord* out, std::string_view* payload) {
  size_t pos = 0;
  uint64_t v = 0;
  if (!GetBe(bytes, &pos, 4, &v) || bytes.size() - 4 != v) return false;
  MediaRecord r;
  if (!GetBe(bytes, &pos, 1, &v) || v == 0 || v > kMaxSidLength || bytes.size() - pos < v) return false;
  r.sid.assign(bytes.substr(pos, static_cast<size_t>(v)));
  pos += static_cast<size_t>(v);
  if (!IsValidSid(r.sid) || !GetBe(bytes, &pos, 1, &v)) return false;
  r.flags = static_cast<uint8_t>(v);
  if (!GetBe(bytes, &pos, 8, &r.pts_us) || !GetBe(bytes, &pos, 2, &v)) return false;
  r.w = static_cast<uint16_t>(v);
  if (!GetBe(bytes, &pos, 2, &v)) return false;
  r.h = static_cast<uint16_t>(v);
  if (!GetBe(bytes, &pos, 8, &r.ltr)) return false;
  if (r.flags & kMediaCrop) {
    for (uint16_t& c : r.crop) {
      if (!GetBe(bytes, &pos, 2, &v)) return false;
      c = static_cast<uint16_t>(v);
    }
  }
  if (r.flags & kMediaContent) {
    if (!GetBe(bytes, &pos, 4, &v)) return false;
    r.content = static_cast<uint32_t>(v);
  }
  if (bytes.size() - pos > PayloadLimit(r.flags)) return false;
  *payload = bytes.substr(pos);
  *out = std::move(r);
  return true;
}

std::optional<MediaControl> ParseMediaControl(const Request& req) {
  const ArgMap& a = req.args;
  MediaControl c{};
  size_t keys = 0;
  if (req.op == "encode") {
    c.kind = MediaControl::Kind::Encode;
    keys = 5;
    auto tab = a.find("tab");
    if (tab == a.end() || tab->second.empty()) return std::nullopt;
    c.tab = tab->second;
    if (!RangeArg(a, "bitrate", kMinCastBitrate, kMaxCastBitrate, &c.bitrate) ||
        !RangeArg(a, "fps", 1, kMaxMediaFps, &c.fps) ||
        !RangeArg(a, "maxPixels", kMinMediaPixels, kMaxCastArea, &c.max_pixels)) {
      return std::nullopt;
    }
    if (auto stills = a.find("stills"); stills != a.end()) {
      if (stills->second != "true" && stills->second != "false") return std::nullopt;
      c.stills = stills->second == "true";
      keys++;
    }
    if (auto codec = a.find("codec"); codec != a.end()) {
      if (codec->second != "h264" && codec->second != "hevc444") return std::nullopt;
      c.full_colour = codec->second == "hevc444";
      keys++;
    }
  } else if (req.op == "rate") {
    c.kind = MediaControl::Kind::Rate;
    keys = 3;
    if (!RangeArg(a, "bitrate", kMinCastBitrate, kMaxCastBitrate, &c.bitrate) ||
        !RangeArg(a, "fps", 1, kMaxMediaFps, &c.fps)) {
      return std::nullopt;
    }
  } else if (req.op == "keyframe" || req.op == "refresh" || req.op == "stop") {
    c.kind = req.op == "keyframe" ? MediaControl::Kind::Keyframe
             : req.op == "refresh" ? MediaControl::Kind::Refresh
                                   : MediaControl::Kind::Stop;
    keys = 1;
  } else if (req.op == "ltr") {
    c.kind = MediaControl::Kind::Ltr;
    keys = 2;
    auto t = a.find("tokens");
    if (t == a.end() || !TokensArg(t->second, &c.tokens)) return std::nullopt;
  } else if (req.op == "hold") {
    c.kind = MediaControl::Kind::Hold;
    keys = 2;
    auto on = a.find("on");
    if (on == a.end() || (on->second != "true" && on->second != "false")) return std::nullopt;
    c.on = on->second == "true";
  } else {
    return std::nullopt;
  }
  // Every op takes sid; the found keys above + sid account for `keys`, so a size match = no extra key.
  if (a.size() != keys || !SidArg(a, &c.sid)) return std::nullopt;
  return c;
}

MediaBacklog::Verdict MediaBacklog::Offer(const std::string& sid, size_t bytes, bool keyframe, bool ended) {
  Entry& e = entries_[sid];
  if (e.lost && !keyframe && !ended) return Verdict::Drop;
  e.lost = false;
  if (!ended && e.queued > 0 && e.queued + bytes > kMediaLostAt) {
    e.lost = true;
    return Verdict::Lost;
  }
  e.queued += bytes;
  total_ += bytes;
  return Verdict::Queue;
}

MediaBacklog::Verdict MediaBacklog::OfferStill(const std::string& sid, size_t bytes) {
  Entry& e = entries_[sid];
  if (e.lost || e.still > 0) return Verdict::Drop;
  e.still = bytes;
  total_ += bytes;
  return Verdict::Queue;
}

void MediaBacklog::StillSent(const std::string& sid, size_t bytes) {
  auto it = entries_.find(sid);
  if (it == entries_.end()) return;
  size_t n = std::min(bytes, it->second.still);
  it->second.still -= n;
  total_ -= n;
}

void MediaBacklog::Sent(const std::string& sid, size_t bytes) {
  auto it = entries_.find(sid);
  if (it == entries_.end()) return;
  size_t n = bytes < it->second.queued ? bytes : it->second.queued;
  it->second.queued -= n;
  total_ -= n;
}

void MediaBacklog::Forget(const std::string& sid) {
  auto it = entries_.find(sid);
  if (it == entries_.end()) return;
  total_ -= it->second.queued + it->second.still;
  entries_.erase(it);
}

size_t MediaBacklog::Queued(const std::string& sid) const {
  auto it = entries_.find(sid);
  return it == entries_.end() ? 0 : it->second.queued;
}

size_t MediaBacklog::Total() const { return total_; }

bool MediaBacklog::IsLost(const std::string& sid) const {
  auto it = entries_.find(sid);
  return it != entries_.end() && it->second.lost;
}

std::pair<int, int> CastBudget(const std::vector<double>& max_pixels, double page_w_px, double page_h_px) {
  if (max_pixels.empty()) return {0, 0};
  double m = std::max(1.0, *std::max_element(max_pixels.begin(), max_pixels.end()));
  double w, h;
  if (!(page_w_px > 0) || !(page_h_px > 0)) {
    w = std::round(std::sqrt(m * 16 / 9));
    h = std::round(w * 9 / 16);
  } else {
    double k = std::min(1.0, std::sqrt(m / (page_w_px * page_h_px)));
    w = std::floor(page_w_px * k);
    h = std::floor(page_h_px * k);
  }
  return {static_cast<int>(std::clamp(w, 1.0, 4096.0)), static_cast<int>(std::clamp(h, 1.0, 4096.0))};
}

namespace {

// Page pixels Page.startScreencast puts on a cast limited to box (page scaled down into it, aspect kept).
double FittedArea(std::pair<int, int> box, double pw, double ph) {
  double bw = box.first, bh = box.second;
  if (!(pw > 0) || !(ph > 0)) return bw * bh;
  double k = std::min({1.0, bw / pw, bh / ph});
  return pw * k * ph * k;
}

}  // namespace

std::pair<int, int> CastBox(const std::vector<double>& max_pixels, std::pair<int, int> op_box, double page_w_px,
                            double page_h_px) {
  std::pair<int, int> media = CastBudget(max_pixels, page_w_px, page_h_px);
  bool op = op_box.first > 0 && op_box.second > 0;
  if (!op) return media;
  if (media.first <= 0) return op_box;
  return FittedArea(media, page_w_px, page_h_px) > FittedArea(op_box, page_w_px, page_h_px) ? media : op_box;
}

CastSizer::Act CastSizer::Update(std::pair<int, int> box) {
  bool wanted = box.first > 0 && box.second > 0;
  want_ = wanted ? box : std::pair<int, int>{0, 0};
  if (!casting_) {
    if (!wanted) return Act::None;
    casting_ = true;
    live_ = box;
    return Act::Start;
  }
  if (!wanted) {
    casting_ = false;
    live_ = {0, 0};
    return Act::Stop;
  }
  return box == live_ ? Act::None : Act::Schedule;
}

std::optional<std::pair<int, int>> CastSizer::Fire() {
  if (!casting_ || want_ == live_) return std::nullopt;
  live_ = want_;
  return live_;
}

MediaSids::Verdict MediaSids::Encode(const std::string& sid, const std::string& tab, std::string* old_tab,
                                     uint64_t* gen) {
  if (retired_.count(sid)) return Verdict::Retired;
  auto it = live_.find(sid);
  if (it == live_.end() && live_.size() + retired_.size() >= cap_) return Verdict::Full;
  bool moves = it != live_.end() && it->second.tab != tab;
  if ((it == live_.end() && live_.size() >= total_) || ((it == live_.end() || moves) && LiveOnTab(tab) >= per_tab_)) {
    *old_tab = it == live_.end() ? std::string() : it->second.tab;
    return Verdict::TooMany;
  }
  *gen = ++next_gen_;
  if (it != live_.end()) {
    *old_tab = it->second.tab;
    it->second = {tab, *gen};
    return Verdict::Replace;
  }
  live_[sid] = {tab, *gen};
  return Verdict::Create;
}

size_t MediaSids::LiveOnTab(const std::string& tab) const {
  size_t n = 0;
  for (const auto& [sid, l] : live_) n += l.tab == tab;
  return n;
}

double ShrunkMediaBudget(int w, int h) {
  return std::max(kMinMediaPixels, std::floor(static_cast<double>(std::max(w, 0)) * std::max(h, 0) / 2));
}

bool MediaSids::Current(const std::string& sid, uint64_t gen) const {
  auto it = live_.find(sid);
  return it != live_.end() && it->second.gen == gen;
}

const std::string* MediaSids::TabOf(const std::string& sid) const {
  auto it = live_.find(sid);
  return it == live_.end() ? nullptr : &it->second.tab;
}

bool MediaSids::End(const std::string& sid, std::string* tab) {
  auto it = live_.find(sid);
  if (it == live_.end()) return false;
  *tab = it->second.tab;
  live_.erase(it);
  retired_.insert(sid);
  return true;
}

std::vector<std::string> MediaSids::EndTab(const std::string& tab) {
  std::vector<std::string> gone;
  for (auto it = live_.begin(); it != live_.end();) {
    if (it->second.tab == tab) {
      gone.push_back(it->first);
      retired_.insert(it->first);
      it = live_.erase(it);
    } else {
      ++it;
    }
  }
  return gone;
}

std::vector<std::pair<std::string, std::string>> MediaSids::Lost() {
  std::vector<std::pair<std::string, std::string>> all;
  for (const auto& [sid, l] : live_) all.emplace_back(sid, l.tab);
  live_.clear();
  retired_.clear();
  return all;
}

}  // namespace pbh
