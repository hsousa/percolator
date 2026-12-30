// Tests for media_channel.h (#317): record codec (golden bytes, bounds, garbage/truncation/oversize), control-line
// parsing (exact key sets, ranges, hostile tokens), per-sid backlog (2 MiB lost-until-keyframe, 64 MiB connection cap).
#include <algorithm>
#include <cstring>
#include <random>
#include <string>

#include "../src/args.h"
#include "../src/cast_frame.h"
#include "../src/media_channel.h"
#include "../src/protocol.h"
#include "png_fixture.h"
#include "test_main.h"

using namespace pbh;

static Request Req(std::string op, std::map<std::string, std::string> args) {
  Request r;
  r.id = 1;
  r.op = std::move(op);
  r.args = std::move(args);
  return r;
}

static void TestRecordGolden() {
  MediaRecord r;
  r.sid = "m1";
  r.flags = kMediaKeyframe;
  r.pts_us = 0x0102;
  r.w = 640;
  r.h = 360;
  r.ltr = 5;
  auto bytes = EncodeMediaRecord(r, std::string_view("\x00\x00\x00\x01\x65", 5));
  CHECK(bytes.has_value());
  // len counts everything after itself: sidLen 1 + sid 2 + flags 1 + pts 8 + w 2 + h 2 + ltr 8 + payload 5 = 29.
  const unsigned char want[] = {0, 0, 0, 29, 2, 'm', '1', 1, 0, 0, 0, 0, 0, 0, 1, 2, 2, 0x80, 1, 0x68,
                                0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 1, 0x65};
  std::string expect(reinterpret_cast<const char*>(want), sizeof want);
  CHECK(bytes && *bytes == expect);
  MediaRecord back;
  std::string_view payload;
  CHECK(DecodeMediaRecord(*bytes, &back, &payload));
  CHECK(back.sid == "m1" && back.flags == kMediaKeyframe && back.pts_us == 0x0102 && back.w == 640 && back.h == 360 && back.ltr == 5);
  CHECK(payload.size() == 5);
}

static void TestRecordBounds() {
  MediaRecord r;
  r.sid = "";
  CHECK(!EncodeMediaRecord(r, "x").has_value());
  r.sid = std::string(33, 'a');
  CHECK(!EncodeMediaRecord(r, "x").has_value());
  r.sid = "a b";
  CHECK(!EncodeMediaRecord(r, "x").has_value());
  r.sid = "ok";
  CHECK(!EncodeMediaRecord(r, std::string(kMaxMediaPayload + 1, 'x')).has_value());
  r.flags = kMediaCrop;
  r.crop[0] = 1; r.crop[1] = 2; r.crop[2] = 3; r.crop[3] = 4;
  auto crop = EncodeMediaRecord(r, "p");
  MediaRecord back;
  std::string_view payload;
  CHECK(crop && DecodeMediaRecord(*crop, &back, &payload) && back.crop[3] == 4 && payload == "p");
  // Truncated, len lying, trailing data: refused.
  CHECK(!DecodeMediaRecord(crop->substr(0, crop->size() - 9), &back, &payload));
  std::string lying = *crop;
  lying[3] = static_cast<char>(lying[3] + 1);
  CHECK(!DecodeMediaRecord(lying, &back, &payload));
  CHECK(!DecodeMediaRecord(*crop + "x", &back, &payload));
}

static std::string Be32(uint32_t v) {
  std::string s(4, '\0');
  for (int i = 0; i < 4; i++) s[static_cast<size_t>(i)] = static_cast<char>((v >> (24 - 8 * i)) & 0xff);
  return s;
}

// Hand-built records: len + body. Every one is refused by the decoder.
static void TestRecordGarbage() {
  MediaRecord back;
  std::string_view payload;
  const std::string tail(1 + 8 + 2 + 2 + 8, '\0');  // flags 0, pts, w, h, ltr
  struct Row {
    const char* what;
    std::string bytes;
  };
  std::vector<Row> rows = {
      {"empty", ""},
      {"3 bytes", std::string(3, '\0')},
      {"len 0", Be32(0)},
      {"len only, claims more", Be32(10)},
      {"sidLen 0", Be32(static_cast<uint32_t>(1 + tail.size())) + std::string(1, '\0') + tail},
      {"sidLen 33", Be32(static_cast<uint32_t>(1 + 33 + tail.size())) + std::string(1, '\x21') + std::string(33, 'a') + tail},
      {"sid with a slash", Be32(static_cast<uint32_t>(1 + 2 + tail.size())) + std::string(1, '\x02') + "a/" + tail},
      {"sid with a NUL", Be32(static_cast<uint32_t>(1 + 2 + tail.size())) + std::string(1, '\x02') + std::string("a\0", 2) + tail},
      {"sidLen past the end", Be32(5) + std::string(1, '\x20') + "abcd"},
      {"header cut after sid", Be32(1 + 2 + 5) + std::string(1, '\x02') + "ab" + std::string(5, '\0')},
      {"crop flag without crop", Be32(static_cast<uint32_t>(1 + 2 + tail.size() + 4)) + std::string(1, '\x02') + "ab" +
                                      std::string(1, static_cast<char>(kMediaCrop)) + std::string(tail.size() - 1, '\0') +
                                      std::string(4, '\0')},
      {"len 0xffffffff", Be32(0xffffffffu) + std::string(64, 'x')},
  };
  for (const Row& row : rows) CHECK_CTX(!DecodeMediaRecord(row.bytes, &back, &payload), row.what);
  // A minimal valid record (empty payload) decodes; a payload over kMaxMediaPayload does not.
  std::string ok = Be32(static_cast<uint32_t>(1 + 2 + tail.size())) + std::string(1, '\x02') + "ab" + tail;
  CHECK(DecodeMediaRecord(ok, &back, &payload) && back.sid == "ab" && payload.empty());
  std::string big = Be32(static_cast<uint32_t>(1 + 2 + tail.size() + kMaxMediaPayload + 1)) + std::string(1, '\x02') +
                    "ab" + tail + std::string(kMaxMediaPayload + 1, 'p');
  CHECK(!DecodeMediaRecord(big, &back, &payload));
  // Every prefix of a valid crop record is refused; random bytes never crash (ASan/UBSan) and are refused unless
  // they happen to be well-formed.
  MediaRecord r;
  r.sid = "s_1-Z";
  r.flags = kMediaCrop | kMediaKeyframe;
  auto whole = EncodeMediaRecord(r, "payload");
  CHECK(whole.has_value());
  for (size_t n = 0; whole && n < whole->size(); n++) CHECK_CTX(!DecodeMediaRecord(whole->substr(0, n), &back, &payload), std::to_string(n).c_str());
  std::mt19937 rng(317);
  for (int i = 0; i < 2000; i++) {
    std::string junk(rng() % 64, '\0');
    for (char& c : junk) c = static_cast<char>(rng() & 0xff);
    if (DecodeMediaRecord(junk, &back, &payload)) CHECK(IsValidSid(back.sid));
  }
}

static void TestRecordLimitsAccepted() {
  MediaRecord r;
  r.sid = std::string(kMaxSidLength, 'Z');
  r.flags = kMediaEnded;
  r.pts_us = UINT64_MAX;
  r.w = 0xffff;
  r.h = 0xffff;
  r.ltr = UINT64_MAX;
  std::string pay(kMaxMediaPayload, '\x7f');
  auto bytes = EncodeMediaRecord(r, pay);
  CHECK(bytes && bytes->size() == 4 + 1 + kMaxSidLength + 1 + 8 + 2 + 2 + 8 + kMaxMediaPayload);
  MediaRecord back;
  std::string_view payload;
  CHECK(bytes && DecodeMediaRecord(*bytes, &back, &payload) && back.sid == r.sid && back.pts_us == UINT64_MAX &&
        back.w == 0xffff && back.ltr == UINT64_MAX && back.flags == kMediaEnded && payload.size() == kMaxMediaPayload);
  // Crop absent without the flag: the crop fields of the input are not written.
  r.crop[0] = 9;
  r.flags = 0;
  auto no_crop = EncodeMediaRecord(r, "");
  CHECK(no_crop && DecodeMediaRecord(*no_crop, &back, &payload) && back.crop[0] == 0);
  CHECK(IsValidSid("a") && IsValidSid("A-z_09") && !IsValidSid("") && !IsValidSid("a.b") && !IsValidSid("é") &&
        !IsValidSid(std::string(33, 'a')));
}

// Content id and stills (#1521).
static void TestStillRecords() {
  MediaRecord r, back;
  std::string_view payload;
  r.sid = "m1";
  r.flags = kMediaKeyframe | kMediaCrop | kMediaContent;
  r.crop[3] = 7;
  r.content = 0xdeadbeef;
  auto bytes = EncodeMediaRecord(r, "x");
  CHECK(bytes && DecodeMediaRecord(*bytes, &back, &payload) && back.content == 0xdeadbeef && back.crop[3] == 7 && payload == "x");
  for (size_t n = 0; bytes && n < bytes->size(); n++) CHECK_CTX(!DecodeMediaRecord(bytes->substr(0, n), &back, &payload), std::to_string(n).c_str());
  r.flags = 0;
  bytes = EncodeMediaRecord(r, "x");
  CHECK(bytes && DecodeMediaRecord(*bytes, &back, &payload) && back.content == 0);  // not written without the flag
  // Only a still may pass the frame limit, up to its own.
  std::string big(kMaxMediaPayload + 1, 'p'), over(kMaxStillPayload + 1, 'p');
  CHECK(!EncodeMediaRecord(r, big));
  r.flags = kMediaStill | kMediaContent;
  bytes = EncodeMediaRecord(r, big);
  CHECK(bytes && DecodeMediaRecord(*bytes, &back, &payload) && payload.size() == big.size() && !EncodeMediaRecord(r, over));
}

static void TestPngSize() {
  std::string png("\x89PNG\r\n\x1a\n\0\0\0\rIHDR\0\0\x08\x98\0\0\x07\x08", 24);
  auto size = PngSize(png);
  CHECK(size && size->first == 2200 && size->second == 1800);
  for (size_t n = 0; n < png.size(); n++) CHECK_CTX(!PngSize(png.substr(0, n)), std::to_string(n).c_str());
  std::string zero = png, wide = png, jpeg = png;
  zero[18] = zero[19] = '\0';
  wide[17] = '\x01';  // 67736
  jpeg[1] = 'J';
  CHECK(!PngSize(zero) && !PngSize(wide) && !PngSize(jpeg));
}

static void TestSettleRules() {
  CHECK(SettleBitrate(300e3) == 1.2e6 && SettleBitrate(4e6) == 16e6 && SettleBitrate(16e6) == 50e6);
  CHECK(SettleBitrate(80e6) == 80e6);  // never lowers it
  StillPacer p;
  CHECK(p.delay() == StillPacer::kStillDelay);
  p.Changed(1);  // no still out: nothing learnt
  CHECK(p.delay() == StillPacer::kStillDelay);
  // Outdated at once, over and over: the wait doubles up to the cap.
  double want = StillPacer::kStillDelay;
  for (int i = 0; i < 8; i++) {
    p.Captured(10 + i);
    p.Changed(10.5 + i);
    want = std::min(want * 2, StillPacer::kMaxStillDelay);
    CHECK(p.delay() == want);
    p.Changed(10.6 + i);  // counted once per still
    CHECK(p.delay() == want);
  }
  p.Captured(30);
  p.Changed(31);  // lasted
  CHECK(p.delay() == StillPacer::kStillDelay);
}

static void TestControlParsing() {
  auto st = [](const char* v) {
    return ParseMediaControl(Req("encode", {{"tab", "t1"}, {"sid", "m1"}, {"bitrate", "4000000"}, {"fps", "60"}, {"maxPixels", "2073600"}, {"stills", v}}));
  };
  CHECK(st("true") && st("true")->stills && st("false") && !st("false")->stills && !st("") && !st("1"));
  CHECK(!ParseMediaControl(Req("rate", {{"sid", "m1"}, {"bitrate", "4000000"}, {"fps", "30"}, {"stills", "true"}})));
  auto codec = [](const char* v) {
    return ParseMediaControl(Req("encode", {{"tab", "t1"}, {"sid", "m1"}, {"bitrate", "4000000"}, {"fps", "60"}, {"maxPixels", "2073600"}, {"stills", "true"}, {"codec", v}}));
  };
  CHECK(codec("hevc444") && codec("hevc444")->full_colour && codec("hevc444")->stills);
  CHECK(codec("h264") && !codec("h264")->full_colour && !codec("") && !codec("hevc"));
  CHECK(!ParseMediaControl(Req("rate", {{"sid", "m1"}, {"bitrate", "4000000"}, {"fps", "30"}, {"codec", "hevc444"}})));
  auto e = ParseMediaControl(Req("encode", {{"tab", "t1"}, {"sid", "m1"}, {"bitrate", "4000000"}, {"fps", "60"}, {"maxPixels", "2073600"}}));
  CHECK(e && e->kind == MediaControl::Kind::Encode && e->tab == "t1" && e->max_pixels == 2073600);
  CHECK(!ParseMediaControl(Req("encode", {{"tab", "t1"}, {"sid", "m1"}, {"bitrate", "4000000"}, {"fps", "61"}, {"maxPixels", "2073600"}})));
  CHECK(!ParseMediaControl(Req("encode", {{"tab", "t1"}, {"sid", "m1"}, {"bitrate", "1"}, {"fps", "60"}, {"maxPixels", "2073600"}})));
  CHECK(!ParseMediaControl(Req("encode", {{"tab", "t1"}, {"sid", "m1"}, {"bitrate", "4e6"}, {"fps", "60"}, {"maxPixels", "99999999999"}})));
  CHECK(!ParseMediaControl(Req("encode", {{"sid", "m1"}, {"bitrate", "4000000"}, {"fps", "60"}, {"maxPixels", "2073600"}})));
  CHECK(!ParseMediaControl(Req("rate", {{"sid", "m1"}, {"bitrate", "4000000"}, {"fps", "30"}, {"extra", "1"}})));
  CHECK(ParseMediaControl(Req("hold", {{"sid", "m1"}, {"on", "true"}}))->on);
  CHECK(!ParseMediaControl(Req("hold", {{"sid", "m1"}, {"on", "yes"}})));
  auto l = ParseMediaControl(Req("ltr", {{"sid", "m1"}, {"tokens", "1,18446744073709551615"}}));
  CHECK(l && l->tokens.size() == 2 && l->tokens[1] == UINT64_MAX);
  CHECK(!ParseMediaControl(Req("ltr", {{"sid", "m1"}, {"tokens", "0"}})));
  CHECK(!ParseMediaControl(Req("ltr", {{"sid", "m1"}, {"tokens", "1,,2"}})));
  CHECK(!ParseMediaControl(Req("ltr", {{"sid", "m1"}, {"tokens", "18446744073709551616"}})));
  std::string many;
  for (int i = 1; i <= 65; i++) many += (i > 1 ? "," : "") + std::to_string(i);
  CHECK(!ParseMediaControl(Req("ltr", {{"sid", "m1"}, {"tokens", many}})));
  CHECK(ParseMediaControl(Req("stop", {{"sid", "m1"}})));
  CHECK(!ParseMediaControl(Req("stop", {{"sid", "../x"}})));
  CHECK(!ParseMediaControl(Req("screencast", {{"sid", "m1"}})));
}

static void TestControlEdges() {
  using K = MediaControl::Kind;
  const std::map<std::string, std::string> enc = {
      {"tab", "t1"}, {"sid", "m1"}, {"bitrate", "4000000"}, {"fps", "60"}, {"maxPixels", "2073600"}};
  auto with = [&](const std::string& key, const std::string& value) {
    auto a = enc;
    a[key] = value;
    return Req("encode", a);
  };
  auto without = [&](const std::string& key) {
    auto a = enc;
    a.erase(key);
    return Req("encode", a);
  };
  // Range edges (inclusive).
  CHECK(ParseMediaControl(with("bitrate", "100000")) && ParseMediaControl(with("bitrate", "100000000")));
  CHECK(!ParseMediaControl(with("bitrate", "99999")) && !ParseMediaControl(with("bitrate", "100000001")));
  CHECK(ParseMediaControl(with("fps", "1")) && !ParseMediaControl(with("fps", "0")) && !ParseMediaControl(with("fps", "0.5")));
  CHECK(ParseMediaControl(with("maxPixels", "4096")) && !ParseMediaControl(with("maxPixels", "4095")));
  CHECK(ParseMediaControl(with("maxPixels", std::to_string(static_cast<long long>(kMaxCastArea)))));
  CHECK(!ParseMediaControl(with("maxPixels", std::to_string(static_cast<long long>(kMaxCastArea) + 1))));
  // Not numbers, empty, hostile.
  for (const char* bad : {"", "nan", "inf", "-4000000", "4000000x", " 4000000", "0x10"}) {
    CHECK_CTX(!ParseMediaControl(with("bitrate", bad)), bad);
  }
  for (const char* key : {"tab", "sid", "bitrate", "fps", "maxPixels"}) CHECK_CTX(!ParseMediaControl(without(key)), key);
  CHECK(!ParseMediaControl(with("tab", "")));
  CHECK(!ParseMediaControl(with("sid", std::string(33, 'a'))) && ParseMediaControl(with("sid", std::string(32, 'a'))));
  CHECK(!ParseMediaControl(with("on", "true")));  // a key of another op
  // Top-level tab ignored.
  Request top = Req("stop", {{"sid", "m1"}});
  top.tab = "t9";
  CHECK(ParseMediaControl(top));
  // Each op: its exact key set, nothing missing, nothing extra.
  auto r = ParseMediaControl(Req("rate", {{"sid", "m1"}, {"bitrate", "200000"}, {"fps", "30"}}));
  CHECK(r && r->kind == K::Rate && r->bitrate == 200000 && r->fps == 30);
  CHECK(!ParseMediaControl(Req("rate", {{"sid", "m1"}, {"bitrate", "200000"}})));
  CHECK(!ParseMediaControl(Req("rate", {{"sid", "m1"}, {"bitrate", "200000"}, {"fps", "61"}})));
  auto k = ParseMediaControl(Req("keyframe", {{"sid", "m1"}}));
  CHECK(k && k->kind == K::Keyframe && k->sid == "m1");
  auto f = ParseMediaControl(Req("refresh", {{"sid", "m1"}}));
  CHECK(f && f->kind == K::Refresh);
  CHECK(!ParseMediaControl(Req("keyframe", {{"sid", "m1"}, {"x", "1"}})) && !ParseMediaControl(Req("refresh", {})));
  CHECK(!ParseMediaControl(Req("stop", {})) && !ParseMediaControl(Req("stop", {{"sid", ""}})));
  auto s = ParseMediaControl(Req("stop", {{"sid", "m1"}}));
  CHECK(s && s->kind == K::Stop);
  auto h = ParseMediaControl(Req("hold", {{"sid", "m1"}, {"on", "false"}}));
  CHECK(h && h->kind == K::Hold && !h->on);
  CHECK(!ParseMediaControl(Req("hold", {{"sid", "m1"}})) && !ParseMediaControl(Req("hold", {{"sid", "m1"}, {"on", "TRUE"}})));
  // Tokens: hostile forms refused; 64 accepted.
  for (const char* bad : {"", ",", "1,", ",1", "+1", "-1", " 1", "1 ", "1.0", "0x1", "a", "1;2", "00"}) {
    CHECK_CTX(!ParseMediaControl(Req("ltr", {{"sid", "m1"}, {"tokens", bad}})), bad);
  }
  std::string sixty_four;
  for (int i = 1; i <= 64; i++) sixty_four += (i > 1 ? "," : "") + std::to_string(i);
  auto l = ParseMediaControl(Req("ltr", {{"sid", "m1"}, {"tokens", sixty_four}}));
  CHECK(l && l->kind == K::Ltr && l->tokens.size() == kMaxLtrTokens && l->tokens[63] == 64);
  CHECK(!ParseMediaControl(Req("ltr", {{"sid", "m1"}})));
  CHECK(!ParseMediaControl(Req("ltr", {{"sid", "m1"}, {"tokens", "1"}, {"on", "true"}})));
  for (const char* op : {"", "media", "auth", "Encode", "stop "}) CHECK_CTX(!ParseMediaControl(Req(op, {{"sid", "m1"}})), op);
}

static void TestBacklog() {
  MediaBacklog b;
  CHECK(b.Offer("a", kMediaLostAt, false) == MediaBacklog::Verdict::Queue);
  CHECK(b.Offer("a", 1, false) == MediaBacklog::Verdict::Lost);   // over 2 MiB queued: first drop marks lost
  CHECK(b.IsLost("a"));
  CHECK(b.Offer("a", 1, false) == MediaBacklog::Verdict::Drop);   // still lost, P frames drop
  CHECK(b.Offer("b", 10, false) == MediaBacklog::Verdict::Queue); // another viewer unaffected
  b.Sent("a", kMediaLostAt);
  CHECK(b.Offer("a", 5, false) == MediaBacklog::Verdict::Drop);   // drained but lost until a keyframe
  CHECK(b.Offer("a", 5, true) == MediaBacklog::Verdict::Queue);   // keyframe readmits
  CHECK(!b.IsLost("a"));
  CHECK(b.Total() == 15);
  b.Forget("a");
  CHECK(b.Total() == 10 && b.Queued("a") == 0);
  MediaBacklog big;
  for (int i = 0; i < 40; i++) big.Offer("s" + std::to_string(i), kMediaLostAt, true);
  CHECK(big.OverConnectionLimit());
}

static void TestStillBacklog() {
  using V = MediaBacklog::Verdict;
  MediaBacklog b;
  CHECK(b.OfferStill("a", 5 << 20) == V::Queue && b.Total() == 5 << 20 && b.Queued("a") == 0);
  CHECK(b.Offer("a", kMediaLostAt, false) == V::Queue);  // video's own limit is untouched
  CHECK(b.OfferStill("a", 1) == V::Drop && !b.IsLost("a"));  // one waiting at a time
  b.StillSent("a", 5 << 20);
  CHECK(b.Total() == kMediaLostAt && b.OfferStill("a", 7) == V::Queue);
  CHECK(b.Offer("a", 1, false) == V::Lost);
  b.StillSent("a", 7);
  CHECK(b.OfferStill("a", 7) == V::Drop && b.IsLost("a"));  // behind: never readmits
  CHECK(b.OfferStill("z", 9) == V::Queue);
  b.Forget("z");
  b.Forget("a");
  CHECK(b.Total() == 0);
  b.StillSent("a", 7);
  CHECK(b.Total() == 0);
}

static void TestBacklogEdges() {
  using V = MediaBacklog::Verdict;
  MediaBacklog b;
  // A record bigger than kMediaLostAt on an empty queue is admitted (a big keyframe), the next one is not.
  CHECK(b.Offer("k", kMediaLostAt + 100, true) == V::Queue);
  CHECK(b.Offer("k", 1, true) == V::Lost);  // a keyframe that does not fit marks lost again (another keyframe asked)
  CHECK(b.Offer("k", 1, true) == V::Lost && b.IsLost("k"));
  b.Sent("k", kMediaLostAt + 100);
  CHECK(b.Queued("k") == 0 && b.Offer("k", 1, false) == V::Drop);
  CHECK(b.Offer("k", 1, true) == V::Queue && !b.IsLost("k"));
  // An ended record is always admitted past the per-sid limit (only the connection cap applies), lost or not:
  // otherwise the daemon would never learn the session ended.
  MediaBacklog e;
  CHECK(e.Offer("x", kMediaLostAt, true) == V::Queue);
  CHECK(e.Offer("x", 9, true, true) == V::Queue && e.Queued("x") == kMediaLostAt + 9);
  CHECK(e.Offer("y", kMediaLostAt, true) == V::Queue && e.Offer("y", 1, false) == V::Lost);
  CHECK(e.Offer("y", 9, false, true) == V::Queue && e.Total() == 2 * kMediaLostAt + 18);
  // Exactly at the threshold: queued; one byte more: lost.
  MediaBacklog t;
  CHECK(t.Offer("a", kMediaLostAt - 1, false) == V::Queue && t.Offer("a", 1, false) == V::Queue);
  CHECK(t.Queued("a") == kMediaLostAt && t.Offer("a", 1, false) == V::Lost);
  // Sent saturates; an unknown sid is ignored (Forget already took its bytes off the total).
  t.Sent("a", kMediaLostAt * 4);
  CHECK(t.Queued("a") == 0 && t.Total() == 0);
  CHECK(t.Offer("b", 7, false) == V::Queue);
  t.Sent("nobody", 100);
  t.Forget("nobody");
  CHECK(t.Total() == 7 && !t.IsLost("nobody") && t.Queued("nobody") == 0);
  t.Forget("b");
  t.Sent("b", 7);
  CHECK(t.Total() == 0);
  // Connection limit: strictly over 64 MiB.
  MediaBacklog c;
  for (int i = 0; i < 32; i++) c.Offer("s" + std::to_string(i), kMediaLostAt, false);
  CHECK(c.Total() == kMediaDropConnectionAt && !c.OverConnectionLimit());
  c.Offer("x", 1, false);
  CHECK(c.OverConnectionLimit());
}

static void TestCastBudget() {
  CHECK((CastBudget({}, 2000, 1400) == std::pair<int, int>{0, 0}));
  // Page 2000x1400 px, largest budget 1280x720 = 921600 px: scaled k = sqrt(921600 / 2.8e6).
  auto b = CastBudget({640.0 * 360, 1280.0 * 720}, 2000, 1400);
  CHECK(b.first * b.second <= 1280 * 720 && b.first >= 1140 && b.first <= 1150);
  // Budget larger than the page: page size, never upscaled.
  CHECK((CastBudget({4096.0 * 2304}, 1000, 700) == std::pair<int, int>{1000, 700}));
  // Absurd page: sides capped at 4096.
  auto c = CastBudget({4096.0 * 2304}, 16384, 100);
  CHECK(c.first <= 4096 && c.second >= 1);
  // Unknown page size (0): the budget as a 16:9 box.
  auto d = CastBudget({1280.0 * 720}, 0, 0);
  CHECK(d.first == 1280 && d.second == 720);
  // Order of budgets does not matter; exact values (floor).
  CHECK((CastBudget({1280.0 * 720, 640.0 * 360}, 2000, 1400) == std::pair<int, int>{1147, 803}));
  // Tiny budget on a huge page: never 0 a side.
  auto e = CastBudget({kMinMediaPixels}, 16384, 2);
  CHECK(e.first >= 1 && e.second >= 1 && e.first <= 4096);
  // One side unknown counts as unknown.
  CHECK((CastBudget({1280.0 * 720}, 1000, 0) == std::pair<int, int>{1280, 720}));
}

static void TestCastBox() {
  using P = std::pair<int, int>;
  // Nothing wants a cast.
  CHECK((CastBox({}, {0, 0}, 1800, 1402) == P{0, 0}));
  // The screencast op alone: its own box (Page.startScreencast fits the page into it).
  CHECK((CastBox({}, {1280, 800}, 1800, 1402) == P{1280, 800}));
  // Media alone: CastBudget.
  CHECK((CastBox({1280.0 * 720}, {0, 0}, 1800, 1402) == CastBudget({1280.0 * 720}, 1800, 1402)));
  // Both: whichever puts more page pixels on the cast. 1280x720 budget (~920k fitted) beats the op's 1280x800 box
  // (1027x800 fitted); a 640x360 budget loses to it.
  CHECK((CastBox({1280.0 * 720}, {1280, 800}, 1800, 1402) == CastBudget({1280.0 * 720}, 1800, 1402)));
  CHECK((CastBox({640.0 * 360}, {1280, 800}, 1800, 1402) == P{1280, 800}));
  // Page unknown: the op box's own area counts.
  CHECK((CastBox({640.0 * 360}, {1280, 800}, 0, 0) == P{1280, 800}));
}

static void TestCastSizer() {
  using A = CastSizer::Act;
  using P = std::pair<int, int>;
  CastSizer s;
  CHECK(!s.casting() && s.Update({0, 0}) == A::None && !s.Fire());
  // First session: start at once.
  CHECK(s.Update({1280, 720}) == A::Start && s.casting() && (s.live() == P{1280, 720}));
  // Same box again (a second session with a smaller budget): nothing.
  CHECK(s.Update({1280, 720}) == A::None && !s.Fire());
  // A bigger budget: debounced restart; several changes in the window coalesce to the last one.
  CHECK(s.Update({1920, 1080}) == A::Schedule);
  CHECK(s.Update({1600, 900}) == A::Schedule);
  auto f = s.Fire();
  CHECK(f && (*f == P{1600, 900}) && (s.live() == P{1600, 900}));
  CHECK(!s.Fire());  // a second timer of the same window: nothing left to do
  // Changed and changed back before the timer: no restart.
  CHECK(s.Update({800, 450}) == A::Schedule);
  CHECK(s.Update({1600, 900}) == A::None);
  CHECK(!s.Fire());
  // Last session gone: stop at once; a pending restart then does nothing.
  CHECK(s.Update({640, 360}) == A::Schedule);
  CHECK(s.Update({0, 0}) == A::Stop && !s.casting());
  CHECK(!s.Fire() && s.Update({0, 0}) == A::None);
  // Start again after a stop: at once, at the new box.
  CHECK(s.Update({640, 360}) == A::Start && (s.live() == P{640, 360}));
  // Stopped from outside (tab closed): Reset forgets the live box.
  s.Reset();
  CHECK(!s.casting() && !s.Fire() && s.Update({640, 360}) == A::Start);
}

static void TestMediaSids() {
  using V = MediaSids::Verdict;
  MediaSids m;
  std::string old;
  uint64_t g1 = 0, g2 = 0;
  CHECK(m.Encode("a", "t1", &old, &g1) == V::Create && m.live() == 1);
  CHECK(m.TabOf("a") && *m.TabOf("a") == "t1" && m.Current("a", g1));
  // Encode with a live sid: replace (the old session goes first, possibly on another tab); a queued encode made for
  // the old one is no longer current.
  CHECK(m.Encode("a", "t2", &old, &g2) == V::Replace && old == "t1" && g2 != g1);
  CHECK(!m.Current("a", g1) && m.Current("a", g2) && *m.TabOf("a") == "t2" && m.live() == 1);
  // Stop: gone and retired; never reused on this connection (socket ForgetMediaSid accounting).
  std::string tab;
  CHECK(m.End("a", &tab) && tab == "t2" && !m.TabOf("a") && !m.Current("a", g2));
  CHECK(m.Encode("a", "t1", &old, &g1) == V::Retired && !m.TabOf("a") && m.IsRetired("a"));
  CHECK(!m.End("a", &tab));        // a second stop: unknown (logged, ignored)
  CHECK(!m.End("nobody", &tab));   // unknown sid
  // Tab end: every sid of that tab, retired, other tabs untouched.
  CHECK(m.Encode("b", "t1", &old, &g1) == V::Create);
  CHECK(m.Encode("c", "t1", &old, &g1) == V::Create);
  CHECK(m.Encode("d", "t2", &old, &g2) == V::Create);
  auto gone = m.EndTab("t1");
  CHECK((gone == std::vector<std::string>{"b", "c"}) && m.live() == 1 && m.IsRetired("b") && m.IsRetired("c"));
  CHECK(m.EndTab("t1").empty() && m.EndTab("nope").empty());
  CHECK(m.Encode("b", "t2", &old, &g1) == V::Retired);
  // A stop racing a queued encode (tab not ready yet): the encode is no longer current when the tab gets ready.
  uint64_t q = 0;
  CHECK(m.Encode("e", "t3", &old, &q) == V::Create);
  CHECK(m.End("e", &tab) && !m.Current("e", q));
  // Connection lost: everything ends, the retired set is forgotten (a new connection has a fresh backlog).
  auto all = m.Lost();
  CHECK(all.size() == 1 && all[0].first == "d" && all[0].second == "t2" && m.live() == 0);
  CHECK(!m.IsRetired("a") && m.Encode("a", "t1", &old, &g1) == V::Create);
  CHECK(m.Lost().size() == 1 && m.Lost().empty());
  // Bounded: live + retired <= cap. Past it a new sid is Full (not recorded, so it stays refused); a live sid still
  // replaces, a retired one is still Retired; Lost frees it all.
  MediaSids small(3);
  uint64_t g = 0;
  CHECK(small.Encode("x", "t", &old, &g) == V::Create && small.Encode("y", "t", &old, &g) == V::Create);
  CHECK(small.End("x", &tab) && small.Encode("z", "t", &old, &g) == V::Create);
  uint64_t before = g;
  CHECK(small.Encode("w", "t", &old, &g) == V::Full && g == before && !small.TabOf("w") && !small.IsRetired("w"));
  CHECK(small.Encode("w", "t", &old, &g) == V::Full);
  CHECK(small.Encode("y", "t2", &old, &g) == V::Replace && old == "t");
  CHECK(small.Encode("x", "t", &old, &g) == V::Retired);
  CHECK(small.EndTab("t") == std::vector<std::string>{"z"} && small.Encode("w", "t", &old, &g) == V::Full);
  CHECK(small.Lost().size() == 1 && small.Encode("w", "t", &old, &g) == V::Create);
  CHECK(MediaSids().Encode("a", "t", &old, &g) == V::Create && kMaxMediaSids == 65536);
  // Live session caps: per tab and in all. TooMany = not recorded (no gen, not retired); a stop frees a slot.
  CHECK(kMaxMediaSessionsPerTab == 8 && kMaxMediaSessions == 32);
  MediaSids caps(100, 2, 3);
  CHECK(caps.Encode("a", "t1", &old, &g) == V::Create && caps.Encode("b", "t1", &old, &g) == V::Create);
  before = g;
  CHECK(caps.Encode("c", "t1", &old, &g) == V::TooMany && g == before && old.empty() && !caps.TabOf("c"));
  CHECK(!caps.IsRetired("c") && caps.LiveOnTab("t1") == 2);
  CHECK(caps.Encode("a", "t1", &old, &g) == V::Replace);  // same tab: a replace takes no new slot
  CHECK(caps.Encode("c", "t2", &old, &g) == V::Create && caps.LiveOnTab("t2") == 1);
  CHECK(caps.Encode("d", "t3", &old, &g) == V::TooMany);  // 3 live in all
  CHECK(caps.Encode("c", "t1", &old, &g) == V::TooMany && old == "t2");  // moving onto a full tab
  CHECK(caps.End("b", &tab) && caps.Encode("c", "t1", &old, &g) == V::Replace && old == "t2");
  CHECK(caps.LiveOnTab("t1") == 2 && caps.LiveOnTab("t2") == 0 && caps.Encode("d", "t1", &old, &g) == V::TooMany);
  // Oversize keyframe: half the frame's pixels, floor kMinMediaPixels.
  CHECK(ShrunkMediaBudget(2560, 1600) == 2560.0 * 1600 / 2);
  CHECK(ShrunkMediaBudget(64, 64) == kMinMediaPixels && ShrunkMediaBudget(-1, 5) == kMinMediaPixels);
}

// #1528: a dropping encoder's picture shrinks to what the rate carries, and grows back with it.
static void TestDropGuard() {
  constexpr int kFull = 2560 * 1600;
  DropGuard g;
  // A drop now and then is nothing.
  for (int i = 0; i < 60; i++) CHECK(!g.Encoded(i % 3 == 0, 4e6, kFull));
  CHECK(g.cap() == 0);
  for (int i = 0; i < 12; i++) g.Encoded(false, 4e6, kFull);
  for (int i = 0; i < 5; i++) CHECK(!g.Encoded(true, 4e6, kFull));
  CHECK(g.Encoded(true, 4e6, kFull) && g.cap() == static_cast<int>(4e6 / 2.7));
  // Still dropping: smaller again, from a fresh window, but never under the least.
  int cap = g.cap();
  for (int i = 0; i < 5; i++) CHECK(!g.Encoded(true, 4e6, cap));
  CHECK(g.Encoded(true, 4e6, cap) && g.cap() == static_cast<int>(cap * 0.7));
  for (int i = 0; i < 100; i++) g.Encoded(true, 1e5, g.cap());
  CHECK(g.cap() == DropGuard::kMinPixels);
  // Up again only at twice the rate it was set at, however much that carries: the size was too much for this page.
  DropGuard hard;
  for (int i = 0; i < 6; i++) hard.Encoded(true, 4e6, 1280 * 800);
  cap = hard.cap();
  CHECK(cap == static_cast<int>(1280 * 800 * 0.7) && !hard.Rate(3.9e6, 1280 * 800) && !hard.Rate(7.9e6, 1280 * 800) && hard.cap() == cap);
  CHECK(hard.Rate(8e6, 1280 * 800) && hard.cap() == 0 && !hard.Rate(50e6, 1280 * 800));
  DropGuard big;
  for (int i = 0; i < 6; i++) big.Encoded(true, 4e6, kFull);
  CHECK(big.Rate(8e6, kFull) && big.cap() == static_cast<int>(8e6 / 2.7) && !big.Rate(15e6, kFull) && big.Rate(16e6, kFull) && big.cap() == 0);
  // At rest it is whole, and stays so over a caret's blinks; dense movement brings the size back at once.
  DropGuard rest;
  CHECK(!rest.Rest());
  for (int i = 0; i < 6; i++) rest.Encoded(true, 4e6, kFull);
  cap = rest.cap();
  CHECK(rest.Rest() && rest.cap() == 0 && !rest.Rest() && !rest.Rate(4e6, kFull));
  for (int i = 0; i < 30; i++) CHECK(!rest.Encoded(i % 12 == 0, 4e6, kFull));
  CHECK(rest.Encoded(true, 4e6, kFull) && rest.cap() == cap);
  // A better link meanwhile: nothing left of it.
  CHECK(rest.Rest() && !rest.Rate(8e6, kFull));
  for (int i = 0; i < 5; i++) CHECK(!rest.Encoded(true, 8e6, kFull));
}

static void TestSplitCastMessage() {
  auto m = SplitCastMessage(R"({"data":"QUJD","metadata":{"timestamp":1.5},"sessionId":7})");
  CHECK(m && m->base64 == "QUJD" && m->rest == R"({"metadata":{"timestamp":1.5},"sessionId":7})");
  // Another order, spacing, an escape, nothing after the picture, cut short: the whole JSON is parsed instead.
  for (std::string_view other : {R"({"sessionId":7,"data":"QUJD"})", R"({ "data":"QUJD","sessionId":7})", R"({"data":"QU\"JD","sessionId":7})",
                                 R"({"data":"QUJD"})", R"({"data":"","sessionId":7})", R"({"data":"QUJD)", R"({"data":")", R"({"data":"QUJD")", ""}) {
    CHECK_CTX(!SplitCastMessage(other), std::string(other).c_str());
  }
}

static std::vector<uint8_t> Noise(size_t n) {
  std::mt19937 rng(7);
  std::vector<uint8_t> v(n);
  for (uint8_t& b : v) b = static_cast<uint8_t>(rng());
  return v;
}

static void TestCastPng() {
  using pbh_test::MakePng;
  using pbh_test::PngSpec;
  constexpr int w = 37, h = 71;  // odd, and over two bands of rows
  for (int channels : {3, 4}) {
    std::vector<uint8_t> px = Noise(static_cast<size_t>(w * h * channels));
    for (std::vector<uint8_t> filters : {std::vector<uint8_t>{0}, {1}, {2}, {2, 0, 1, 2, 2}}) {
      for (size_t idat : {size_t{1}, size_t{1000}, size_t{1} << 20}) {
        std::string png = MakePng({w, h, channels, filters, idat}, px);
        auto info = CastPngInfo(png);
        CHECK(info && info->width == w && info->height == h && info->channels == channels);
        // Cropped to even, rows padded: nothing written past a row's pixels.
        constexpr size_t cw = w - 1, ch = h - 1, stride = cw * 4 + 12;
        std::vector<uint8_t> out(stride * ch, 9);
        CHECK(DecodeCastPng(png, cw, ch, out.data(), stride));
        bool right = true;
        for (size_t y = 0; y < ch; y++) {
          for (size_t x = 0; x < cw; x++) {
            const uint8_t *a = &px[(y * w + x) * static_cast<size_t>(channels)], *b = &out[y * stride + x * 4];
            right = right && b[0] == a[2] && b[1] == a[1] && b[2] == a[0] && b[3] == 255;
          }
          for (size_t i = cw * 4; i < stride; i++) right = right && out[y * stride + i] == 9;
        }
        CHECK(right);
      }
    }
  }
}

static void TestCastPngRefused() {
  using pbh_test::MakePng;
  constexpr int w = 40, h = 40;
  std::vector<uint8_t> px = Noise(w * h * 3), out(w * h * 4);
  auto decodes = [&](const std::string& png) { return DecodeCastPng(png, w, h, out.data(), w * 4); };
  const std::string good = MakePng({w, h, 3, {2}, 1000}, px);
  CHECK(decodes(good));
  // More than the picture has, a row that does not fit, nothing.
  CHECK(!DecodeCastPng(good, w + 1, h, out.data(), w * 8) && !DecodeCastPng(good, w, h + 1, out.data(), w * 4));
  CHECK(!DecodeCastPng(good, w, h, out.data(), w * 4 - 1) && !DecodeCastPng(good, 0, h, out.data(), w * 4) && !DecodeCastPng(good, w, -1, out.data(), w * 4));
  // Kinds left to ImageIO: Average and Paeth rows, 16 bits, interlaced, a palette or grey.
  CHECK(!decodes(MakePng({w, h, 3, {2, 3}, 1000}, px)) && !decodes(MakePng({w, h, 3, {4}, 1000}, px)));
  CHECK(!CastPngInfo(MakePng({w, h, 3, {2}, 1000, 16}, px)) && !CastPngInfo(MakePng({w, h, 3, {2}, 1000, 8, 1}, px)));
  for (char type : {char{0}, char{3}, char{4}}) {
    std::string other = good;
    other[25] = type;
    CHECK(!CastPngInfo(other) && !decodes(other));
  }
  // Sides of 0 or past the limit.
  for (size_t at : {16u, 20u}) {
    std::string big = good, none = good;
    big[at] = 1;
    none[at + 3] = 0;
    CHECK(!CastPngInfo(big) && !CastPngInfo(none));
  }
  CHECK(!CastPngInfo("") && !CastPngInfo("\xff\xd8\xff") && !decodes(good.substr(0, 8)));
  // Cut anywhere, or bytes changed anywhere: refused or decoded, never past a buffer (ASan).
  for (size_t n = 0; n < good.size(); n++) {
    bool ok = decodes(std::string(good.data(), n));
    if (n < good.size() / 2) CHECK(!ok);
  }
  std::mt19937 rng(3);
  for (int i = 0; i < 4000; i++) {
    std::string bad = good;
    for (int k = 0; k < 3; k++) bad[rng() % bad.size()] = static_cast<char>(rng());
    decodes(bad);
  }
  // Too little picture data for the size it says.
  std::string tall = good;
  tall[23] = 41;
  std::vector<uint8_t> more(w * 41 * 4);
  CHECK(!DecodeCastPng(tall, w, 41, more.data(), w * 4));
}

int main() {
  TestDropGuard();
  TestSplitCastMessage();
  TestCastPng();
  TestCastPngRefused();
  TestCastBudget();
  TestCastBox();
  TestCastSizer();
  TestMediaSids();
  TestRecordGolden();
  TestRecordBounds();
  TestRecordGarbage();
  TestRecordLimitsAccepted();
  TestControlParsing();
  TestControlEdges();
  TestBacklog();
  TestBacklogEdges();
  TestStillBacklog();
  TestStillRecords();
  TestPngSize();
  TestSettleRules();
  return pbh_test::TestExit("media");
}
