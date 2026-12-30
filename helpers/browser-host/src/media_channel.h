// The media connection (#317): binary records host -> daemon on the second socket connection, NDJSON control lines
// daemon -> host. Pure C++ (std only): unit tested by tests/media_tests.cc. Used by socket_server.mm (MediaBacklog)
// and the media sessions (ParseMediaControl, EncodeMediaRecord).
#pragma once

#include <cstddef>
#include <cstdint>
#include <map>
#include <optional>
#include <set>
#include <string>
#include <utility>
#include <string_view>
#include <vector>

#include "protocol.h"

namespace pbh {

inline constexpr uint8_t kMediaKeyframe = 1, kMediaRefresh = 2, kMediaHevc = 4, kMediaCrop = 8, kMediaContent = 0x10, kMediaStill = 0x20,
                         kMediaEnded = 0x80;
inline constexpr size_t kMaxSidLength = 32;                    // [A-Za-z0-9_-]{1,32}
inline constexpr size_t kMaxMediaPayload = size_t{4} << 20;    // = SimulatorWire.maxFramePayload
// A lossless still (kMediaStill, #1521): one PNG record. The DevTools reply cap (cast.h kPBHMaxReply) bounds it first.
inline constexpr size_t kMaxStillPayload = size_t{8} << 20;    // = SimulatorWire.maxStillBytes
inline constexpr size_t kMediaLostAt = size_t{2} << 20;        // per sid queued bytes
inline constexpr size_t kMediaDropConnectionAt = size_t{64} << 20;
inline constexpr size_t kMaxLtrTokens = 64;
inline constexpr double kMinMediaPixels = 4096, kMaxMediaFps = 60;

struct MediaRecord {
  std::string sid;
  uint8_t flags = 0;
  uint64_t pts_us = 0;
  uint16_t w = 0, h = 0;
  uint64_t ltr = 0;  // token + 1, 0 = not an LTR frame
  uint16_t crop[4] = {0, 0, 0, 0};  // only with kMediaCrop
  uint32_t content = 0;  // only with kMediaContent: which picture this is (equal = the same picture, better encoded)
};
// u32 len (bytes after len) | u8 sidLen | sid | u8 flags | u64 pts | u16 w | u16 h | u64 ltr | [4 x u16 crop] | [u32 content] | payload.
// Big-endian. nullopt: bad sid, payload over kMaxMediaPayload (a still: kMaxStillPayload).
std::optional<std::string> EncodeMediaRecord(const MediaRecord& r, std::string_view payload);
// One whole record (len included) -> header + payload view into `bytes`; false on any bound violation or trailing data.
bool DecodeMediaRecord(std::string_view bytes, MediaRecord* out, std::string_view* payload);
bool IsValidSid(std::string_view sid);
// Width and height of a PNG from its signature and IHDR; nullopt = not a PNG, a zero side or one over 65535.
std::optional<std::pair<int, int>> PngSize(std::string_view png);

struct MediaControl {
  enum class Kind { Encode, Rate, Keyframe, Refresh, Ltr, Hold, Stop };
  Kind kind;
  std::string sid, tab;          // tab: Encode only
  double bitrate = 0, fps = 0;   // Encode, Rate
  double max_pixels = 0;         // Encode
  std::vector<uint64_t> tokens;  // Ltr (token + 1 values as sent in records)
  bool on = false;               // Hold
  bool stills = false;           // Encode (optional arg `stills` "true"|"false"): send lossless stills
  bool full_colour = false;      // Encode (optional arg `codec` "h264"|"hevc444"): HEVC 4:4:4 (#1528), records with kMediaHevc
};
// op encode{tab,sid,bitrate,fps,maxPixels[,stills][,codec]} | rate{sid,bitrate,fps} | keyframe{sid} | refresh{sid} | ltr{sid,tokens:"a,b"}
// | hold{sid,on:true|false} | stop{sid}. Exactly these args (no extra), bitrate kMinCastBitrate...kMaxCastBitrate,
// fps 1...60, maxPixels kMinMediaPixels...kMaxCastArea, tokens 1...kMaxLtrTokens decimal u64 >= 1. nullopt = refused.
// The request's top-level `tab` is ignored (encode carries its tab as an arg).
std::optional<MediaControl> ParseMediaControl(const Request& req);

// Per-sid queue accounting on the media connection.
class MediaBacklog {
 public:
  enum class Verdict { Queue, Drop, Lost };  // Lost: first drop past kMediaLostAt: caller requests a keyframe
  // A sid with nothing queued always admits one record (a keyframe can exceed kMediaLostAt: payload up to
  // kMaxMediaPayload), else lost-until-keyframe would never end. An ended record (kMediaEnded) is always queued, past
  // kMediaLostAt and lost or not (only the connection cap applies): it is the sid's last word to the daemon.
  // `still`: queued only while the sid is not lost and has no still waiting (Drop otherwise, never Lost); its bytes count
  // for the connection cap alone, never against the sid's video.
  Verdict Offer(const std::string& sid, size_t bytes, bool keyframe, bool ended = false);
  Verdict OfferStill(const std::string& sid, size_t bytes);
  void StillSent(const std::string& sid, size_t bytes);
  void Sent(const std::string& sid, size_t bytes);  // bytes of that sid written to the socket; unknown sid ignored
  void Forget(const std::string& sid);
  size_t Queued(const std::string& sid) const;
  size_t Total() const;
  size_t Sids() const { return entries_.size(); }  // sids with an entry (queued or lost state)
  bool IsLost(const std::string& sid) const;
  bool OverConnectionLimit() const { return Total() > kMediaDropConnectionAt; }

 private:
  struct Entry {
    size_t queued = 0;
    size_t still = 0;
    bool lost = false;
  };
  std::map<std::string, Entry> entries_;
  size_t total_ = 0;
};

// Settled pages (#1521): Chromium casts on change only, so once a page stops changing the last picture is encoded again
// kSettlePasses times, kSettlePassInterval apart, at SettleBitrate: measured on a 1136x1814 page at 4 Mbit/s, 33.5 dB for
// the first frame and 37.8 dB after 8 boosted passes (each <= 30 KB; without the boost most passes are dropped); dense
// text needs more than 8.
inline constexpr double kSettleDelay = 0.1, kSettlePassInterval = 1.0 / 30;
inline constexpr int kSettlePasses = 12;
// 4x the session's rate, so a slow link's passes stay proportional to it; at most kMaxSettleBitrate (or the rate itself).
inline constexpr double kMaxSettleBitrate = 50e6;
double SettleBitrate(double bitrate);

// The size of low-latency H.264 (#1528). Under some bits a pixel its rate control drops frames rather than quality: dense text
// scrolling at 2560x1600 and 4 Mbit/s came out at 3 frames a second. Only then the picture shrinks to what the rate carries
// (measured: 2.4 bit/s a pixel still drops, 2.7 doesn't), and grows back each time the rate has doubled since. A page at rest
// is encoded whole; it stays so until it drops again, which then takes fewer drops (a blinking caret must not resize it).
class DropGuard {
 public:
  static constexpr double kBitsPerPixel = 2.7;
  static constexpr int kWindow = 12, kDrops = 6, kDropsAgain = 2, kMinPixels = 640 * 360;
  // Pixels at most, 0 = no limit.
  int cap() const { return cap_; }
  // One frame of `pixels` given to the encoder at `bitrate`. True = cap() changed.
  bool Encoded(bool dropped, double bitrate, int pixels);
  // True = cap() changed. `full` = the size without a limit.
  bool Rate(double bitrate, int full);
  // The page settled. True = cap() went.
  bool Rest();

 private:
  int cap_ = 0;
  int rested_ = 0;  // the cap before Rest
  double at_ = 0;   // the bitrate the cap was set at
  uint32_t recent_ = 0;  // the last kWindow frames, 1 = dropped
};

// When a settled page's lossless still is due: kStillDelay after the last change (its passes wait the same extra time over
// kSettleDelay). One outdated within kStillWorth s (a blinking caret, a ticking clock) doubles the wait, up to kMaxStillDelay; one that lasted resets it.
class StillPacer {
 public:
  static constexpr double kStillDelay = 0.2, kStillWorth = 1.0, kMaxStillDelay = 3.2;
  double delay() const { return delay_; }
  void Captured(double now) { captured_ = now; }
  void Changed(double now);

 private:
  double delay_ = kStillDelay;
  std::optional<double> captured_;
};

// Cast size (Page.startScreencast maxWidth, maxHeight) for a tab's media sessions (spec decision 5: viewers never
// resize the page; the cast carries the largest viewer budget, each encoder scales down to its own). m = largest of
// `max_pixels`: the page's aspect scaled down so w*h <= m (never up), each side floor'ed, then clamped to 1...4096
// (even rounding left to Chromium). Page unknown (a side <= 0): m as a 16:9 box. Empty list: {0,0} = no cast.
std::pair<int, int> CastBudget(const std::vector<double>& max_pixels, double page_w_px, double page_h_px);
// The box a tab casts at: CastBudget of the media sessions or the `screencast` op's own box (op {0,0} = not running),
// whichever puts more page pixels on the cast once the page is fitted inside (as Page.startScreencast fits it: scaled
// down, aspect kept). {0,0} = nothing wants a cast.
std::pair<int, int> CastBox(const std::vector<double>& max_pixels, std::pair<int, int> op_box, double page_w_px,
                            double page_h_px);

// When a tab's screencast starts, restarts and stops (screencast.mm drives it; the debounce timer is its own).
class CastSizer {
 public:
  enum class Act {
    None,      // nothing to do (also: changed back to the live box, so a pending restart does nothing)
    Start,     // not casting, a box is wanted: start at once at live()
    Stop,      // casting, nothing wanted ({0,0}): stop at once
    Schedule,  // casting, the wanted box differs from live(): restart after the debounce (Fire)
  };
  Act Update(std::pair<int, int> box);
  // Debounce elapsed: the box to restart at (now live()), nullopt when not casting or already there.
  std::optional<std::pair<int, int>> Fire();
  // The cast stopped from outside (tab closed): not casting, nothing pending.
  void Reset() { *this = CastSizer(); }
  bool casting() const { return casting_; }
  std::pair<int, int> live() const { return live_; }

 private:
  bool casting_ = false;
  std::pair<int, int> live_{0, 0}, want_{0, 0};
};

// Media session ids (host-global, one media connection at a time) -> tab. A sid is never reused on a connection: once
// stopped or ended it is retired (an encode naming it is refused), so the socket's per-sid accounting
// (SocketServer::ForgetMediaSid keeps a record already on the wire; its later byte count would land on a new stream of
// the same sid) never mixes two streams. An encode naming a live sid replaces that session (same stream, same
// accounting: not forgotten). Generations tell a queued encode (tab not ready yet) whether it is still wanted. Bounded:
// live + retired <= cap (kMaxMediaSids per connection); an encode naming a new sid past it is Full (refused, ended
// invalidRequest, not recorded: the set only shrinks on Lost, so never-reuse holds).
// Live sessions (queued ones count) are capped too: kMaxMediaSessionsPerTab on one tab, kMaxMediaSessions in all (each
// is a VideoToolbox session on the main thread); past either an encode is TooMany (refused, ended invalidRequest, not
// recorded; a live sid that would move onto a full tab keeps its old session: the caller ends it).
inline constexpr size_t kMaxMediaSids = size_t{64} << 10;
inline constexpr size_t kMaxMediaSessionsPerTab = 8, kMaxMediaSessions = 32;
class MediaSids {
 public:
  enum class Verdict { Create, Replace, Retired, Full, TooMany };
  explicit MediaSids(size_t cap = kMaxMediaSids, size_t per_tab = kMaxMediaSessionsPerTab,
                     size_t total = kMaxMediaSessions)
      : cap_(cap), per_tab_(per_tab), total_(total) {}
  // Replace: *old_tab = the replaced session's tab (its session goes first). *gen = this encode's generation.
  // TooMany: *old_tab = the live sid's tab ("" for a new sid), *gen untouched.
  Verdict Encode(const std::string& sid, const std::string& tab, std::string* old_tab, uint64_t* gen);
  size_t LiveOnTab(const std::string& tab) const;
  // The encode of generation `gen` is still the live one for sid (no stop, replace, tab end or loss since).
  bool Current(const std::string& sid, uint64_t gen) const;
  const std::string* TabOf(const std::string& sid) const;
  // stop{sid} or an ended session: gone + retired. false = not live (unknown or already ended: ignored).
  bool End(const std::string& sid, std::string* tab);
  // The tab closed/crashed: its sids (sorted), each gone + retired.
  std::vector<std::string> EndTab(const std::string& tab);
  // The media connection is gone: every live (sid, tab), all gone; retired sids forgotten (the next connection has a
  // fresh backlog, so a sid may start over there).
  std::vector<std::pair<std::string, std::string>> Lost();
  bool IsRetired(const std::string& sid) const { return retired_.count(sid) > 0; }
  size_t live() const { return live_.size(); }

 private:
  struct Live {
    std::string tab;
    uint64_t gen = 0;
  };
  std::map<std::string, Live> live_;
  std::set<std::string> retired_;
  uint64_t next_gen_ = 0;
  size_t cap_, per_tab_, total_;
};

// An encoded keyframe over kMaxMediaPayload (cannot be sent; a keyframe asked again would be as big): the session's
// new pixel budget, half the frame's pixels, at least kMinMediaPixels.
double ShrunkMediaBudget(int w, int h);

}  // namespace pbh
