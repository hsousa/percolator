// Tests for media_session.h + screencast.h (#317) with the real VideoToolbox encoder and a fake DevTools channel: per
// viewer sessions (hold/dirty, maxPixels restart = keyframe, issued-LTR filter, invalidate vs finish), fan-out of one
// page's surface (first session starts, last stops, a new size once it lasts, still page fed at once, replace, held
// sessions skipped), the `screencast` op's run beside media sessions; page_surface.h's hook and context (#325).
// Spins the main run loop (encoder output and paced frames hop to the main queue).
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <VideoToolbox/VideoToolbox.h>

#include <algorithm>
#include <functional>
#include <string>
#include <vector>

#import "../src/media_session.h"
#import "../src/page_surface.h"
#import "../src/screencast.h"
#include "../src/media_channel.h"
#include "test_main.h"

extern "C" void PBHLogNS(NSString *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
  va_end(ap);
  if (getenv("MEDIA_TESTS_LOG")) fprintf(stderr, "%s\n", s.UTF8String);
}

@interface FakeChannel : NSObject <PBHCastChannel>
@property(nonatomic) NSMutableArray<NSString *> *methods;
@property(nonatomic) NSMutableArray<NSDictionary *> *params;
@property(nonatomic) NSMutableArray<void (^)(BOOL, NSData *)> *waiting;  // calls with a `then`, unanswered
@end
@implementation FakeChannel
- (instancetype)init {
  if ((self = [super init])) {
    _methods = [NSMutableArray array];
    _params = [NSMutableArray array];
    _waiting = [NSMutableArray array];
  }
  return self;
}
- (int)send:(NSString *)method params:(NSDictionary *)params {
  [_methods addObject:method];
  [_params addObject:params ? params : @{}];
  return (int)_methods.count;
}
- (int)send:(NSString *)method
       params:(NSDictionary *)params
    sessionId:(NSString *)sessionId
         then:(void (^)(BOOL, NSData *))then {
  (void)sessionId;
  [_waiting addObject:[then copy]];
  return [self send:method params:params];
}
- (void)answer:(BOOL)ok json:(NSString *)json {
  void (^then)(BOOL, NSData *) = _waiting.firstObject;
  if (!then) return;
  [_waiting removeObjectAtIndex:0];
  then(ok, [json dataUsingEncoding:NSUTF8StringEncoding]);
}
- (int)count:(NSString *)method {
  int n = 0;
  for (NSString *m in _methods) n += [m isEqualToString:method];
  return n;
}
- (NSDictionary *)last:(NSString *)method {
  for (NSInteger i = (NSInteger)_methods.count - 1; i >= 0; i--) {
    if ([_methods[(NSUInteger)i] isEqualToString:method]) return _params[(NSUInteger)i];
  }
  return nil;
}
@end

namespace {

void Spin(double secs, const std::function<bool()> &done = nullptr) {
  CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + secs;
  while (CFAbsoluteTimeGetCurrent() < end) {
    if (done && done()) return;
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, false);
  }
}

CVPixelBufferRef MakeBuffer(int w, int h, uint8_t shade) {
  CVPixelBufferRef pb = NULL;
  NSDictionary *attrs = @{(__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey : @{}};
  CVPixelBufferCreate(NULL, (size_t)w, (size_t)h, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)attrs, &pb);
  CVPixelBufferLockBaseAddress(pb, 0);
  uint8_t *p = (uint8_t *)CVPixelBufferGetBaseAddress(pb);
  size_t row = CVPixelBufferGetBytesPerRow(pb);
  for (size_t y = 0; y < (size_t)h; y++) memset(p + y * row, shade, (size_t)w * 4);
  CVPixelBufferUnlockBaseAddress(pb, 0);
  return pb;
}

// A page: what Chromium shows, drawn over in place like Chromium does.
struct Page {
  IOSurfaceRef surface = NULL;
  explicit Page(PBHScreencast *cast) {
    Page *me = this;
    cast.surface = ^IOSurfaceRef {
      return me->surface;
    };
  }
  ~Page() {
    if (surface) CFRelease(surface);
  }
  Page(const Page &) = delete;
  Page &operator=(const Page &) = delete;
  uint8_t *Pixel(int x, int y) {
    return static_cast<uint8_t *>(IOSurfaceGetBaseAddress(surface)) + (size_t)y * IOSurfaceGetBytesPerRow(surface) + (size_t)x * 4;
  }
  void Size(int w, int h, uint32_t format = kCVPixelFormatType_32BGRA) {
    if (surface && IOSurfaceGetWidth(surface) == (size_t)w && IOSurfaceGetHeight(surface) == (size_t)h && IOSurfaceGetPixelFormat(surface) == format)
      return;
    if (surface) CFRelease(surface);
    surface = IOSurfaceCreate((__bridge CFDictionaryRef) @{
      (__bridge NSString *)kIOSurfaceWidth : @(w),
      (__bridge NSString *)kIOSurfaceHeight : @(h),
      (__bridge NSString *)kIOSurfaceBytesPerElement : @4,
      (__bridge NSString *)kIOSurfacePixelFormat : @(format),
    });
  }
  // One colour: (shade, 128, 255 - shade).
  void Draw(PBHScreencast *cast, int w, int h, uint8_t shade) {
    Size(w, h);
    IOSurfaceLock(surface, 0, NULL);
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        const uint8_t bgra[4] = {(uint8_t)(255 - shade), 128, shade, 255};
        memcpy(Pixel(x, y), bgra, 4);
      }
    }
    IOSurfaceUnlock(surface, 0, NULL);
    [cast surfaceChanged];
  }
};

struct Out {
  std::string sid;
  bool key = false;
  int w = 0, h = 0;
  uint64_t ltr = 0;
  uint32_t content = 0;
};

struct Collector {
  std::vector<Out> frames;
  PBHMediaOutput Block() {
    Collector *me = this;
    return ^(NSString *sid, NSData *avcc, PBHFrameInfo info) {
      (void)avcc;
      me->frames.push_back({sid.UTF8String, (bool)info.keyframe, info.width, info.height, info.ltr, info.content});
    };
  }
  size_t CountFor(const std::string &sid) const {
    size_t n = 0;
    for (const Out &o : frames) n += o.sid == sid;
    return n;
  }
  const Out *LastFor(const std::string &sid) const {
    for (auto it = frames.rbegin(); it != frames.rend(); ++it)
      if (it->sid == sid) return &*it;
    return nullptr;
  }
};

void TestSessionBasics() {
  NSInteger live0 = PBHMediaSession.liveCount;
  Collector c;
  @autoreleasepool {
    PBHMediaSession *s = [[PBHMediaSession alloc] initWithSid:@"v1" bitrate:2000000 fps:60 maxPixels:0 output:c.Block()];
    CHECK(PBHMediaSession.liveCount == live0 + 1);
    CHECK([s.sid isEqualToString:@"v1"] && !s.held && !s.dirty && !s.invalidated);
    CVPixelBufferRef pb = MakeBuffer(320, 200, 40);
    [s encode:pb];
    Spin(3, [&] { return c.frames.size() >= 1; });
    CHECK(c.frames.size() == 1 && c.frames[0].sid == "v1" && c.frames[0].key && c.frames[0].w == 320);
    // Held: not encoded, remembered as dirty; release keeps dirty until the caller re-encodes.
    s.held = YES;
    [s encode:pb];
    [s encode:pb];
    Spin(0.3);
    CHECK(c.frames.size() == 1 && s.dirty && s.held);
    s.held = NO;
    CHECK(s.dirty);
    [s encode:pb];
    Spin(3, [&] { return c.frames.size() >= 2; });
    CHECK(c.frames.size() == 2 && !s.dirty && !c.frames[1].key);  // a P frame: nothing asked for a keyframe
    // maxPixels change: the next frame restarts the encoder at the new budget, as a keyframe.
    s.maxPixels = 160 * 100;
    CHECK(s.maxPixels == 160 * 100);
    [s encode:pb];
    Spin(3, [&] { return c.frames.size() >= 3; });
    CHECK(c.frames.size() == 3 && c.frames[2].key && c.frames[2].w * c.frames[2].h <= 160 * 100 && c.frames[2].w > 0);
    // Same value again: no restart (P frame).
    s.maxPixels = 160 * 100;
    [s encode:pb];
    Spin(3, [&] { return c.frames.size() >= 4; });
    CHECK(c.frames.size() == 4 && !c.frames[3].key);
    // Keyframe request.
    [s requestKeyframe];
    [s encode:pb];
    Spin(3, [&] { return c.frames.size() >= 5; });
    CHECK(c.frames.size() == 5 && c.frames[4].key);
    // Rate change keeps the session.
    [s setRate:500000 fps:30];
    CHECK(s.bitrate == 500000 && s.fps == 30);
    // invalidate: silent at once, even for a frame already in the encoder; later encodes do nothing.
    [s encode:pb];
    [s invalidate];
    [s encode:pb];
    Spin(0.5);
    CHECK(c.frames.size() == 5 && s.invalidated);
    CVPixelBufferRelease(pb);
  }
  Spin(0.1);
  CHECK(PBHMediaSession.liveCount == live0);
}

// kPBHMaxEncoderStartFailures failed starts in a row (a 1x1 frame cannot start an encoder) -> onFailed once, later
// turn; a good start resets the count; an invalidated session never reports.
void TestEncoderFailure() {
  PBHEncoderSetRetryIntervalForTesting(0);
  Collector c;
  @autoreleasepool {
    PBHMediaSession *s = [[PBHMediaSession alloc] initWithSid:@"f" bitrate:2000000 fps:60 maxPixels:0 output:c.Block()];
    __block int failed = 0;
    s.onFailed = ^{
      failed++;
    };
    CVPixelBufferRef tiny = MakeBuffer(1, 1, 10), good = MakeBuffer(320, 200, 40);
    [s encode:tiny];
    [s encode:tiny];
    [s encode:good];  // a start succeeds: count back to 0
    Spin(3, [&] { return c.frames.size() >= 1; });
    [s encode:tiny];
    [s encode:tiny];
    Spin(0.1);
    CHECK_CTX(failed == 0, std::to_string(failed).c_str());
    [s encode:tiny];
    CHECK(failed == 0);  // reported on a later turn, not inside encode
    Spin(0.1);
    CHECK(failed == 1);
    [s encode:tiny];
    Spin(0.1);
    CHECK(failed == 1);  // once
    PBHMediaSession *t = [[PBHMediaSession alloc] initWithSid:@"g" bitrate:2000000 fps:60 maxPixels:0 output:c.Block()];
    __block int tFailed = 0;
    t.onFailed = ^{
      tFailed++;
    };
    for (int i = 0; i < 3; i++) [t encode:tiny];
    [t invalidate];
    Spin(0.1);
    CHECK(tFailed == 0);
    // Full colour gives up at the first failed start (#1528).
    PBHMediaSession *u = [[PBHMediaSession alloc] initWithSid:@"h" bitrate:2000000 fps:60 maxPixels:0 output:c.Block()];
    u.fullColour = YES;
    __block int uFailed = 0;
    u.onFailed = ^{
      uFailed++;
    };
    [u encode:tiny];
    Spin(0.1);
    CHECK(uFailed == 1);
    CVPixelBufferRelease(tiny);
    CVPixelBufferRelease(good);
  }
  PBHEncoderSetRetryIntervalForTesting(1);
}

void TestSessionFinish() {
  Collector c;
  PBHMediaSession *s = [[PBHMediaSession alloc] initWithSid:@"op" bitrate:2000000 fps:60 maxPixels:0 output:c.Block()];
  CVPixelBufferRef pb = MakeBuffer(256, 144, 90);
  [s encode:pb];
  [s finish];       // the frame in flight still comes out
  [s encode:pb];    // nothing new after finish
  Spin(1);
  CHECK(c.frames.size() == 1 && s.invalidated);
  CVPixelBufferRelease(pb);
}

void TestSessionLtrFilter() {
  Collector c;
  PBHMediaSession *s = [[PBHMediaSession alloc] initWithSid:@"l" bitrate:2000000 fps:60 maxPixels:0 output:c.Block()];
  // Made-up tokens before anything was issued: ignored.
  CHECK(([s acknowledgeLTR:@[ @1, @2, @999 ]] == 0));
  std::vector<CVPixelBufferRef> bufs;
  for (int i = 0; i < 40; i++) bufs.push_back(MakeBuffer(320, 200, (uint8_t)(i * 6)));
  for (int i = 0; i < 40; i++) {
    [s encode:bufs[(size_t)i]];
    Spin(0.02);
  }
  Spin(2, [&] { return c.frames.size() >= 40; });
  uint64_t issued = 0;
  for (const Out &o : c.frames) {
    if (o.ltr) issued = o.ltr;
  }
  if (!s.ltrEnabled || !issued) {
    printf("media_session: LTR not issued by this encoder (ltrEnabled %d): issued-token checks skipped\n", s.ltrEnabled);
  } else {
    CHECK([s acknowledgeLTR:@[ @(issued + 1000) ]] == 0);  // never issued
    CHECK([s acknowledgeLTR:@[ @(issued) ]] == 1);
    CHECK([s acknowledgeLTR:@[ @(issued) ]] == 0);  // each once
    // A restart (maxPixels change) forgets every issued token.
    uint64_t again = 0;
    for (const Out &o : c.frames) {
      if (o.ltr && o.ltr != issued) again = o.ltr;
    }
    s.maxPixels = 100 * 64;
    [s encode:bufs[0]];
    Spin(2, [&] { return c.frames.size() >= 41; });
    if (again) CHECK([s acknowledgeLTR:@[ @(again) ]] == 0);
  }
  [s invalidate];
  CHECK([s acknowledgeLTR:@[ @1 ]] == 0);
  for (CVPixelBufferRef b : bufs) CVPixelBufferRelease(b);
}

PBHMediaSession *Session(Collector &c, NSString *sid, int maxPixels) {
  return [[PBHMediaSession alloc] initWithSid:sid bitrate:2000000 fps:60 maxPixels:maxPixels output:c.Block()];
}

void TestFanOut() {
  NSInteger casts0 = PBHScreencast.liveCount, sessions0 = PBHMediaSession.liveCount;
  @autoreleasepool {
    PBHScreencast *cast = [[PBHScreencast alloc] initWithDevTools:[FakeChannel new]];
    Page page(cast);
    cast.settleDelay = 60;  // counts single encodes
    Collector c;
    CHECK(!cast.casting && [cast removeSession:@"nope"] == NO && ![cast encodeLatestFor:@"nope"]);
    // Drawn with nobody watching: nothing read.
    page.Draw(cast, 640, 400, 200);
    CFRelease(page.surface);
    page.surface = NULL;
    // First session, no page yet: nothing to encode; its first frame is.
    [cast addSession:Session(c, @"a", 640 * 400)];
    CHECK(cast.casting && cast.sessionCount == 1 && ![cast encodeLatestFor:@"a"]);
    page.Draw(cast, 640, 400, 10);
    Spin(3, [&] { return c.CountFor("a") >= 1; });
    CHECK(c.CountFor("a") == 1 && c.LastFor("a")->key && c.LastFor("a")->w == 640);
    // A second, smaller viewer on a still page: fed at once, scaled to its own budget.
    [cast addSession:Session(c, @"b", 320 * 200)];
    Spin(3, [&] { return c.CountFor("b") >= 1; });
    CHECK(c.CountFor("b") == 1 && c.LastFor("b")->key && c.LastFor("b")->w == 320);
    // Keyframe on a still page.
    PBHMediaSession *a = [cast sessionNamed:@"a"];
    [a requestKeyframe];
    CHECK([cast encodeLatestFor:@"a"]);
    Spin(3, [&] { return c.CountFor("a") >= 2; });
    CHECK(c.CountFor("a") == 2 && c.LastFor("a")->key);
    // One new frame: every session encodes it; a held one only marks itself dirty.
    [cast sessionNamed:@"b"].held = YES;
    size_t a0 = c.CountFor("a"), b0 = c.CountFor("b");
    page.Draw(cast, 640, 400, 60);
    Spin(3, [&] { return c.CountFor("a") > a0; });
    Spin(0.2);
    CHECK(c.CountFor("a") == a0 + 1 && c.CountFor("b") == b0 && [cast sessionNamed:@"b"].dirty);
    // Release with dirty: the caller re-encodes the latest frame for it alone.
    [cast sessionNamed:@"b"].held = NO;
    CHECK([cast encodeLatestFor:@"b"]);
    Spin(3, [&] { return c.CountFor("b") > b0; });
    CHECK(c.CountFor("b") == b0 + 1 && c.CountFor("a") == a0 + 1 && ![cast sessionNamed:@"b"].dirty);
    // A removed session never gets another frame.
    CHECK([cast removeSession:@"a"] && cast.casting);
    size_t aGone = c.CountFor("a");
    page.Draw(cast, 640, 400, 120);
    Spin(3, [&] { return c.CountFor("b") > b0 + 1; });
    Spin(0.2);
    CHECK(c.CountFor("a") == aGone && cast.casting);
    // Replace: the same sid again invalidates the old session (silent), the new one is fed.
    PBHMediaSession *oldB = [cast sessionNamed:@"b"];
    [cast addSession:Session(c, @"b", 320 * 200)];
    CHECK(oldB.invalidated && cast.sessionCount == 1 && [cast sessionNamed:@"b"] != oldB);
    // Last session gone: the cast stops at once; the page drawing on encodes nothing.
    Spin(0.2);
    size_t total = c.frames.size();
    CHECK([cast removeSession:@"b"] && !cast.casting);
    page.Draw(cast, 640, 400, 200);
    Spin(0.3);
    CHECK(c.frames.size() == total);
    // Starting again on the still page: fed what it shows now.
    [cast addSession:Session(c, @"e", 640 * 400)];
    Spin(3, [&] { return c.CountFor("e") >= 1; });
    CHECK(cast.casting && c.CountFor("e") == 1 && c.LastFor("e")->key);
    [cast stopAll];
    CHECK(!cast.casting && cast.sessionCount == 0);
  }
  Spin(0.5);
  CHECK(PBHScreencast.liveCount == casts0);
  CHECK(PBHMediaSession.liveCount == sessions0);
}

// A live resize: many sizes, the encoder starts over once, at the last. An odd side loses its last row or column.
void TestResize() {
  PBHScreencast *cast = [[PBHScreencast alloc] initWithDevTools:[FakeChannel new]];
  Page page(cast);
  cast.settleDelay = 60;
  Collector c;
  [cast addSession:Session(c, @"r", 0)];
  page.Draw(cast, 640, 400, 40);
  Spin(3, [&] { return c.CountFor("r") >= 1; });
  for (int i = 1; i <= 10; i++) {
    page.Draw(cast, 640 + 10 * i, 400, (uint8_t)(40 + i));
    Spin(0.03);
  }
  CHECK(c.CountFor("r") == 1);
  Spin(3, [&] { return c.CountFor("r") >= 2; });
  Spin(0.2);
  CHECK(c.CountFor("r") == 2 && c.LastFor("r")->w == 740 && c.LastFor("r")->key);
  page.Draw(cast, 641, 401, 90);
  Spin(3, [&] { return c.CountFor("r") >= 3; });
  CHECK(c.CountFor("r") == 3 && c.LastFor("r")->w == 640 && c.LastFor("r")->h == 400);
  [cast stopAll];
}

// A page drawing at 120 frames a second is encoded at 60, and its last frame always.
void TestSixtyASecond() {
  PBHScreencast *cast = [[PBHScreencast alloc] initWithDevTools:[FakeChannel new]];
  Page page(cast);
  cast.settleDelay = 60;
  Collector c;
  [cast addSession:Session(c, @"s", 0)];
  CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
  for (int i = 0; i < 120; i++) {
    page.Draw(cast, 320, 200, (uint8_t)(i * 2));
    Spin(start + (i + 1) / 120.0 - CFAbsoluteTimeGetCurrent());
  }
  double took = CFAbsoluteTimeGetCurrent() - start;
  Spin(0.3);
  size_t n = c.CountFor("s");
  CHECK_CTX(n >= 45 && (double)n <= took * 60 + 3, std::to_string(n).c_str());
  [cast startWithMaxW:320 maxH:200];
  CHECK([cast sessionNamed:@"s"].lastContent == c.LastFor("s")->content);
  // Read again: the page shows what was read last.
  uint32_t last = c.LastFor("s")->content;
  [cast surfaceChanged];
  Spin(0.2);
  CHECK([cast sessionNamed:@"s"].lastContent == last);
  [cast stopAll];
}

void TestOpRunBesideSessions() {
  PBHScreencast *cast = [[PBHScreencast alloc] initWithDevTools:[FakeChannel new]];
  Page page(cast);
  cast.settleDelay = 60;  // counts single encodes
  int opFrames = 0;
  int *opp = &opFrames;
  cast.onFrame = ^(NSData *, PBHFrameInfo) {
    (*opp)++;
  };
  // The op alone (stats, summary).
  [cast startWithMaxW:640 maxH:400];
  CHECK(cast.casting);
  page.Draw(cast, 640, 400, 30);
  Spin(3, [&] { return opFrames >= 1; });
  CHECK(opFrames == 1 && [[cast stats][@"frames_encoded"] intValue] == 1);
  // A media session joins: both get the next frame; the op's frames never reach the session's output.
  Collector c;
  [cast addSession:Session(c, @"m", 640 * 400)];
  Spin(3, [&] { return c.CountFor("m") >= 1; });  // fed the cached frame
  page.Draw(cast, 640, 400, 90);
  Spin(3, [&] { return opFrames >= 2 && c.CountFor("m") >= 2; });
  CHECK(opFrames == 2 && c.CountFor("m") == 2 && c.CountFor("op") == 0);
  // A smaller box: the page fitted inside, for the op alone.
  [cast startWithMaxW:320 maxH:400];
  page.Draw(cast, 640, 400, 140);
  Spin(3, [&] { return opFrames >= 3 && c.CountFor("m") >= 3; });
  CHECK(([[cast stats][@"encoded_size"] isEqualToString:@"320x200"]) && c.LastFor("m")->w == 640);
  // Op stop: summary, the cast goes on for the session.
  NSMutableArray *got = [NSMutableArray array];
  [cast stop:^(NSDictionary *s) {
    [got addObject:s];
  }];
  Spin(2, [&] { return got.count > 0; });
  NSDictionary *summary = got.firstObject;
  CHECK(summary && [summary[@"frames_encoded"] intValue] == 3 && [summary[@"limit"] isEqualToString:@"320x400"] &&
        [summary[@"frame_size"] isEqualToString:@"640x400"]);
  CHECK(cast.casting && [cast stats].count == 0);
  // A second stop: empty summary at once.
  NSMutableArray *got2 = [NSMutableArray array];
  [cast stop:^(NSDictionary *s) {
    [got2 addObject:s];
  }];
  NSDictionary *again = got2.firstObject;
  CHECK(again && again.count == 0);
  [cast removeSession:@"m"];
  CHECK(!cast.casting);
}

// encodeLatestFor: (keyframe/refresh/hold release from control lines) is paced per session like the fan-out: a burst
// of asks = the first at once + one deferred, never one encode per ask.
void TestLatestPaced() {
  FakeChannel *ch = [FakeChannel new];
  PBHScreencast *cast = [[PBHScreencast alloc] initWithDevTools:ch];
  Page page(cast);
  cast.settleDelay = 60;  // counts single encodes
  Collector c;
  [cast addSession:Session(c, @"p", 320 * 200)];
  page.Draw(cast, 320, 200, 50);
  Spin(3, [&] { return c.CountFor("p") >= 1; });
  Spin(0.1);
  PBHMediaSession *p = [cast sessionNamed:@"p"];
  CHECK(p.lastEncodeAt > 0 && !p.latestPending);
  size_t n0 = c.CountFor("p");
  for (int i = 0; i < 30; i++) {
    [p requestKeyframe];
    CHECK([cast encodeLatestFor:@"p"]);
  }
  CHECK(p.latestPending);
  Spin(0.5);
  size_t got = c.CountFor("p") - n0;
  CHECK_CTX(got == 2, std::to_string(got).c_str());
  CHECK(!p.latestPending && c.LastFor("p")->key);
  // The deferred one is void once the session is gone.
  size_t n1 = c.CountFor("p");
  CHECK([cast encodeLatestFor:@"p"] && [cast encodeLatestFor:@"p"] && p.latestPending);
  [cast removeSession:@"p"];
  Spin(0.3);
  CHECK(c.CountFor("p") <= n1 + 1 && !cast.casting);
}

NSString *PngJson(int w, int h) {
  CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)w, (size_t)h, 8, 0, cs, (CGBitmapInfo)kCGImageAlphaNoneSkipFirst);
  CGImageRef img = CGBitmapContextCreateImage(ctx);
  NSMutableData *png = [NSMutableData data];
  CGImageDestinationRef dst = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)png, CFSTR("public.png"), 1, NULL);
  CGImageDestinationAddImage(dst, img, NULL);
  CGImageDestinationFinalize(dst);
  CFRelease(dst);
  CGImageRelease(img);
  CGContextRelease(ctx);
  CGColorSpaceRelease(cs);
  return [NSString stringWithFormat:@"{\"data\":\"%@\"}", [png base64EncodedStringWithOptions:0]];
}

struct Shot {
  std::string sid;
  int w, h;
  uint32_t content;
};

// A settled page (#1521): the last frame encoded kSettlePasses more times at the raised bitrate, all the same content;
// the same picture cast again is no change; a new picture takes the viewer's own bitrate back and starts over.
// On any display, one whose pixels are converted too (`display`: ProPhoto).
void TestSettledPasses(CGColorSpaceRef display) {
  FakeChannel *ch = [FakeChannel new];
  PBHScreencast *cast = [[PBHScreencast alloc] initWithDevTools:ch];
  cast.pageColorSpace = ^CGColorSpaceRef {
    return display;
  };
  Page page(cast);
  Collector c;
  [cast addSession:Session(c, @"s", 640 * 400)];
  PBHMediaSession *s = [cast sessionNamed:@"s"];
  page.Draw(cast, 640, 400, 40);
  Spin(3, [&] { return s.lastContent == 1; });
  CHECK(s.lastContent == 1 && s.passesLeft == pbh::kSettlePasses && !s.settling);
  Spin(3, [&] { return s.passesLeft == 0; });
  CHECK(s.passesLeft == 0 && s.settling && s.bitrate == 2000000);
  Spin(0.2);
  CHECK(c.frames.size() >= 2 && c.LastFor("s")->content == 1);  // rate control may drop some passes
  // Chromium drawing the same picture again (a screenshot does that): not a change.
  CFTimeInterval at = s.lastEncodeAt;
  page.Draw(cast, 640, 400, 40);
  Spin(0.3);
  CHECK(s.lastContent == 1 && s.lastEncodeAt == at && s.passesLeft == 0);
  // A new picture.
  page.Draw(cast, 640, 400, 200);
  Spin(3, [&] { return s.lastContent == 2; });
  CHECK(s.lastContent == 2 && !s.settling && s.passesLeft == pbh::kSettlePasses);
  // Held during a pass: the pass is skipped and the passes stop; release resumes the ones left, never all of them.
  Spin(3, [&] { return s.passesLeft == pbh::kSettlePasses - 2; });
  s.held = YES;
  Spin(0.2);
  int left = s.passesLeft;
  CHECK(left > 0 && left < pbh::kSettlePasses && s.dirty);
  s.held = NO;
  CHECK([cast encodeLatestFor:@"s"] && s.passesLeft == left);
  Spin(3, [&] { return s.passesLeft == 0; });
  CHECK(s.passesLeft == 0);
  // A keyframe on the settled page goes at the viewer's bitrate and starts the passes over.
  [s requestKeyframe];
  Spin(0.05);
  CHECK([cast encodeLatestFor:@"s"]);
  Spin(3, [&] { return !s.recoveryAsked; });
  CHECK(!s.settling && s.passesLeft == pbh::kSettlePasses && s.lastContent == 2);
  [cast stopAll];
  Spin(0.3);  // the scheduled pass finds no cast
}

// Two viewers, one held through the other's passes: its own wait for it.
void TestPassesWaitForAHeldViewer() {
  PBHScreencast *cast = [[PBHScreencast alloc] initWithDevTools:[FakeChannel new]];
  Page page(cast);
  Collector c;
  [cast addSession:Session(c, @"fast", 640 * 400)];
  [cast addSession:Session(c, @"slow", 640 * 400)];
  PBHMediaSession *fast = [cast sessionNamed:@"fast"], *slow = [cast sessionNamed:@"slow"];
  page.Draw(cast, 640, 400, 40);
  Spin(3, [&] { return slow.lastContent == 1; });
  slow.held = YES;
  Spin(3, [&] { return fast.passesLeft == 0; });
  CHECK(fast.passesLeft == 0 && slow.passesLeft == pbh::kSettlePasses && slow.dirty);
  slow.held = NO;
  CHECK([cast encodeLatestFor:@"slow"]);
  Spin(3, [&] { return slow.passesLeft == 0; });
  CHECK(slow.passesLeft == 0);
  [cast stopAll];
}

// A caret blinking every 0.4 s: after a few blinks it costs one frame each, no passes; a page that then rests gets them.
void TestPassesBackOff() {
  PBHScreencast *cast = [[PBHScreencast alloc] initWithDevTools:[FakeChannel new]];
  Page page(cast);
  Collector c;
  [cast addSession:Session(c, @"s", 640 * 400)];
  PBHMediaSession *s = [cast sessionNamed:@"s"];
  int left = 0;
  for (int blink = 0; blink < 6; blink++) {
    page.Draw(cast, 640, 400, blink % 2 ? 40 : 200);
    Spin(0.4);
    left = s.passesLeft;
  }
  CHECK(s.lastContent == 6 && left == pbh::kSettlePasses);
  Spin(4, [&] { return s.passesLeft == 0; });
  CHECK(s.passesLeft == 0);
  [cast stopAll];
}

void TestStills() {
  FakeChannel *ch = [FakeChannel new];
  PBHScreencast *cast = [[PBHScreencast alloc] initWithDevTools:ch];
  Page page(cast);
  std::vector<Shot> shots, *sp = &shots;
  cast.onStill = ^(NSString *sid, NSData *png, int w, int h, uint32_t content) {
    CHECK(png.length > 24);
    sp->push_back({sid.UTF8String, w, h, content});
  };
  NSString *const kShot = @"Page.captureScreenshot";
  Collector c;
  // No viewer takes stills: none taken.
  [cast addSession:Session(c, @"old", 640 * 400)];
  page.Draw(cast, 640, 400, 40);
  Spin(0.5);
  CHECK([ch count:kShot] == 0);
  // One joins the settled page: taken at once, for it alone, at the page's own size.
  PBHMediaSession *a = Session(c, @"a", 320 * 200);
  a.stills = YES;
  [cast addSession:a];
  Spin(2, [&] { return [ch count:kShot] == 1; });
  CHECK([ch count:kShot] == 1 && [[ch last:kShot][@"format"] isEqualToString:@"png"]);
  [ch answer:YES json:PngJson(1280, 800)];
  Spin(2, [&] { return !shots.empty(); });
  CHECK(shots.size() == 1 && shots[0].sid == "a" && shots[0].w == 1280 && shots[0].h == 800 && shots[0].content == 1);
  // The frame that taking it caused shows the same picture: no loop.
  page.Draw(cast, 640, 400, 40);
  Spin(0.6);
  CHECK([ch count:kShot] == 1 && shots.size() == 1);
  Spin(0.6);  // the still lasted: the next change waits the short delay again
  // The page changes while one is taken: that one is dropped, the new picture gets its own.
  page.Draw(cast, 640, 400, 90);
  Spin(2, [&] { return [ch count:kShot] == 2; });
  page.Draw(cast, 640, 400, 140);
  Spin(2, [&] { return a.lastContent == 3; });
  [ch answer:YES json:PngJson(1280, 800)];
  Spin(2, [&] { return [ch count:kShot] == 3; });
  CHECK(shots.size() == 1 && [ch count:kShot] == 3);
  // Refused, or not a PNG: no still, and not asked again for this picture.
  [ch answer:NO json:@"{\"code\":-32000}"];
  Spin(0.5);
  CHECK(shots.size() == 1 && [ch count:kShot] == 3);
  // The cast ends while one is taken: nothing comes out, and the next cast takes its own.
  page.Draw(cast, 640, 400, 190);
  Spin(2, [&] { return [ch count:kShot] == 4; });
  [cast stopAll];
  PBHMediaSession *b = Session(c, @"b", 320 * 200);
  b.stills = YES;
  [cast addSession:b];
  page.Draw(cast, 640, 400, 190);
  Spin(2, [&] { return b.lastContent == 5; });
  [ch answer:YES json:PngJson(1280, 800)];
  Spin(3, [&] { return [ch count:kShot] == 5; });
  CHECK(shots.size() == 1 && [ch count:kShot] == 5);
  [ch answer:YES json:PngJson(1280, 800)];
  Spin(2, [&] { return shots.size() == 2; });
  CHECK(shots.size() == 2 && shots[1].sid == "b" && shots[1].content == 5);
  // The same picture at another size takes the still off the viewer's screen: it gets it again, once; a keyframe alone doesn't.
  [b requestKeyframe];
  [cast encodeLatestFor:@"b"];
  Spin(0.4);
  CHECK([ch count:kShot] == 5);
  b.maxPixels = 160 * 100;
  [b requestKeyframe];
  [cast encodeLatestFor:@"b"];
  Spin(2, [&] { return [ch count:kShot] == 6; });
  [ch answer:YES json:PngJson(1280, 800)];
  Spin(2, [&] { return shots.size() == 3; });
  Spin(0.4);
  CHECK(shots.size() == 3 && shots[2].content == 5 && [ch count:kShot] == 6);
  [cast stopAll];
}

// The surface has the display's pixels. Said in the stream (SPS -> format description): sRGB with no
// or an sRGB space, P3 for a P3 display, both with the pixels as they are; a display far from both is converted to P3.
void TestColour() {
  FakeChannel *ch = [FakeChannel new];
  PBHScreencast *cast = [[PBHScreencast alloc] initWithDevTools:ch];
  Page page(cast);
  __block CGColorSpaceRef space = NULL;
  cast.pageColorSpace = ^CGColorSpaceRef {
    return space;
  };
  CGColorSpaceRef spaces[4] = {NULL, CGColorSpaceCreateWithName(kCGColorSpaceSRGB), CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3),
                               CGColorSpaceCreateWithName(kCGColorSpaceROMMRGB)};
  for (int round = 0; round < 4; round++) {
    space = spaces[round];
    bool p3 = round >= 2;
    NSMutableArray<NSData *> *keys = [NSMutableArray array];
    PBHMediaSession *s = [[PBHMediaSession alloc] initWithSid:@"c" bitrate:8000000 fps:60 maxPixels:0
                                                       output:^(NSString *, NSData *avcc, PBHFrameInfo info) {
                                                         if (info.keyframe) [keys addObject:avcc];
                                                       }];
    [cast addSession:s];
    page.Draw(cast, 640, 400, 255);  // (255, 128, 0)
    Spin(3, [&] { return keys.count > 0; });
    NSData *key = keys.firstObject;
    CHECK(key != nil);
    if (!key) return;
    // SPS + PPS lead the keyframe, each after a 4-byte length.
    const uint8_t *bytes = (const uint8_t *)key.bytes;
    auto len = [](const uint8_t *q) { return (size_t)q[0] << 24 | (size_t)q[1] << 16 | (size_t)q[2] << 8 | q[3]; };
    size_t spsLen = len(bytes), ppsLen = len(bytes + 4 + spsLen);
    const uint8_t *sets[2] = {bytes + 4, bytes + 8 + spsLen};
    size_t sizes[2] = {spsLen, ppsLen};
    CMVideoFormatDescriptionRef fmt = NULL;
    CHECK(CMVideoFormatDescriptionCreateFromH264ParameterSets(NULL, 2, sets, sizes, 4, &fmt) == noErr);
    NSDictionary *ext = (__bridge NSDictionary *)CMFormatDescriptionGetExtensions(fmt);
    CHECK([ext[(__bridge NSString *)kCMFormatDescriptionExtension_ColorPrimaries]
        isEqual:(__bridge NSString *)(p3 ? kCMFormatDescriptionColorPrimaries_P3_D65 : kCMFormatDescriptionColorPrimaries_ITU_R_709_2)]);
    CHECK([ext[(__bridge NSString *)kCMFormatDescriptionExtension_TransferFunction]
        isEqual:(__bridge NSString *)kCMFormatDescriptionTransferFunction_sRGB]);
    CHECK([ext[(__bridge NSString *)kCMFormatDescriptionExtension_YCbCrMatrix]
        isEqual:(__bridge NSString *)kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2]);
    // Decoded back: (255,128,0) as it was, but for ProPhoto (out of P3: clipped, its green moves).
    size_t skip = 8 + spsLen + ppsLen;
    CMBlockBufferRef block = NULL;
    CMBlockBufferCreateWithMemoryBlock(NULL, NULL, key.length - skip, NULL, NULL, 0, key.length - skip,
                                       kCMBlockBufferAssureMemoryNowFlag, &block);
    CMBlockBufferReplaceDataBytes(bytes + skip, block, 0, key.length - skip);
    CMSampleBufferRef sample = NULL;
    CMSampleBufferCreateReady(NULL, block, fmt, 1, 0, NULL, 0, NULL, &sample);
    VTDecompressionSessionRef dec = NULL;
    VTDecompressionSessionCreate(NULL, fmt, NULL,
                                 (__bridge CFDictionaryRef) @{(__bridge NSString *)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)},
                                 NULL, &dec);
    __block int r = -1, g = -1, b = -1;
    VTDecompressionSessionDecodeFrameWithOutputHandler(dec, sample, 0, NULL, ^(OSStatus st, VTDecodeInfoFlags, CVImageBufferRef img, CMTime, CMTime) {
      if (st != noErr || !img) return;
      CVPixelBufferLockBaseAddress(img, kCVPixelBufferLock_ReadOnly);
      const uint8_t *q = (const uint8_t *)CVPixelBufferGetBaseAddress(img) + 100 * CVPixelBufferGetBytesPerRow(img) + 400;
      b = q[0], g = q[1], r = q[2];
      CVPixelBufferUnlockBaseAddress(img, kCVPixelBufferLock_ReadOnly);
    });
    VTDecompressionSessionWaitForAsynchronousFrames(dec);
    bool kept = abs(r - 255) <= 5 && abs(g - 128) <= 5 && b <= 6;
    CHECK_CTX(r >= 0 && kept == (round < 3),
              ([NSString stringWithFormat:@"round %d: %d %d %d", round, r, g, b].UTF8String));
    VTDecompressionSessionInvalidate(dec);
    CFRelease(dec);
    CFRelease(sample);
    CFRelease(block);
    CFRelease(fmt);
    [cast stopAll];
  }
  for (CGColorSpaceRef used : spaces) CGColorSpaceRelease(used);
}

using Frames = std::vector<std::pair<NSData *, PBHFrameInfo>>;

// `count` frames from out[0], a keyframe with its parameter sets in front, through one decoder: how far the last one's columns
// (one pixel wide: red, blue, red, blue) are from their colours.
int ColumnsOff(const Frames &out, size_t count, bool full) {
  size_t want = full ? 3 : 2, at = 0;
  const uint8_t *bytes = (const uint8_t *)out[0].first.bytes;
  const uint8_t *sets[3];
  size_t sizes[3];
  for (size_t i = 0; i < want; i++) {
    sizes[i] = (size_t)bytes[at] << 24 | (size_t)bytes[at + 1] << 16 | (size_t)bytes[at + 2] << 8 | bytes[at + 3];
    sets[i] = bytes + at + 4;
    at += 4 + sizes[i];
  }
  CMVideoFormatDescriptionRef fmt = NULL;
  OSStatus made = full ? CMVideoFormatDescriptionCreateFromHEVCParameterSets(NULL, want, sets, sizes, 4, NULL, &fmt)
                       : CMVideoFormatDescriptionCreateFromH264ParameterSets(NULL, want, sets, sizes, 4, &fmt);
  CHECK(made == noErr);
  if (made != noErr) return 255;
  VTDecompressionSessionRef dec = NULL;
  VTDecompressionSessionCreate(NULL, fmt, NULL,
                               (__bridge CFDictionaryRef) @{(__bridge NSString *)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)},
                               NULL, &dec);
  __block int decoded = 0, off = 0;
  for (size_t i = 0; i < count; i++) {
    size_t skip = i == 0 ? at : 0, n = out[i].first.length - skip;
    CMBlockBufferRef block = NULL;
    CMBlockBufferCreateWithMemoryBlock(NULL, NULL, n, NULL, NULL, 0, n, kCMBlockBufferAssureMemoryNowFlag, &block);
    CMBlockBufferReplaceDataBytes((const uint8_t *)out[i].first.bytes + skip, block, 0, n);
    CMSampleBufferRef sample = NULL;
    CMSampleBufferCreateReady(NULL, block, fmt, 1, 0, NULL, 0, NULL, &sample);
    VTDecompressionSessionDecodeFrameWithOutputHandler(dec, sample, 0, NULL, ^(OSStatus st, VTDecodeInfoFlags, CVImageBufferRef img, CMTime, CMTime) {
      if (st != noErr || !img) return;
      decoded++;
      off = 0;
      CVPixelBufferLockBaseAddress(img, kCVPixelBufferLock_ReadOnly);
      const uint8_t *q = (const uint8_t *)CVPixelBufferGetBaseAddress(img) + 100 * CVPixelBufferGetBytesPerRow(img) + 100 * 4;
      for (int x = 0; x < 8; x++) off = std::max(off, 255 - q[x * 4 + (x % 2 ? 0 : 2)]);
      CVPixelBufferUnlockBaseAddress(img, kCVPixelBufferLock_ReadOnly);
    });
    VTDecompressionSessionWaitForAsynchronousFrames(dec);
    CFRelease(sample);
    CFRelease(block);
  }
  CHECK(decoded == (int)count);
  VTDecompressionSessionInvalidate(dec);
  CFRelease(dec);
  CFRelease(fmt);
  return off;
}

// HEVC 4:4:4 (#1528): thin coloured lines keep their colour, which 4:2:0 averages away; a refresh is a keyframe (no LTR);
// settled passes and P frames decode after the keyframe.
void TestFullColour() {
  CHECK(PBHEncoderWarmUp() >= 0);
  int worst[2] = {0, 0};
  for (int full = 0; full < 2; full++) {
    Frames out;
    auto *sink = &out;
    PBHMediaSession *s = [[PBHMediaSession alloc] initWithSid:@"f" bitrate:16000000 fps:60 maxPixels:0
                                                       output:^(NSString *, NSData *avcc, PBHFrameInfo info) {
                                                         sink->push_back({avcc, info});
                                                       }];
    s.fullColour = full == 1;
    // Columns one pixel wide: red, blue, red, blue.
    CVPixelBufferRef pb = MakeBuffer(320, 200, 0);
    CVPixelBufferLockBaseAddress(pb, 0);
    for (size_t y = 0; y < 200; y++) {
      uint8_t *row = (uint8_t *)CVPixelBufferGetBaseAddress(pb) + y * CVPixelBufferGetBytesPerRow(pb);
      for (size_t x = 0; x < 320; x++) row[x * 4 + (x % 2 ? 0 : 2)] = 255;
    }
    CVPixelBufferUnlockBaseAddress(pb, 0);
    [s encode:pb content:1];
    Spin(3, [&] { return out.size() >= 1; });
    s.settling = YES;
    [s encode:pb content:1];
    Spin(3, [&] { return out.size() >= 2; });
    [s requestRefresh];
    [s encode:pb content:1];
    Spin(3, [&] { return out.size() >= 3; });
    CHECK(out.size() == 3);
    if (out.size() != 3) return;
    CHECK(out[0].second.keyframe && !out[1].second.keyframe && out[2].second.keyframe);
    for (auto &[data, info] : out) CHECK((bool)info.hevc == (full == 1) && info.content == 1 && info.width == 320 && info.height == 200);
    if (full) CHECK(!s.ltrEnabled && out[0].second.ltr == 0 && out[1].second.ltr == 0);
    worst[full] = ColumnsOff(out, 2, full);
    CVPixelBufferRelease(pb);
    [s invalidate];
  }
  CHECK_CTX(worst[1] <= 25 && worst[0] >= 80, ([NSString stringWithFormat:@"off by %d in 4:2:0, %d in 4:4:4", worst[0], worst[1]].UTF8String));
}

// The page's own colours reach the 4:4:4 stream, one-pixel columns too; a surface that isn't BGRA is converted first.
void TestSurfaceColours() {
  for (uint32_t format : {(uint32_t)kCVPixelFormatType_32BGRA, (uint32_t)kCVPixelFormatType_ARGB2101010LEPacked}) {
    PBHScreencast *cast = [[PBHScreencast alloc] initWithDevTools:[FakeChannel new]];
    Page page(cast);
    cast.settleDelay = 60;
    page.Size(320, 200, format);
    IOSurfaceLock(page.surface, 0, NULL);
    for (int y = 0; y < 200; y++) {
      for (int x = 0; x < 320; x++) {
        uint32_t px = format == kCVPixelFormatType_32BGRA ? (x % 2 ? 0xff0000ffu : 0xffff0000u) : (x % 2 ? 0xc00003ffu : 0xfff00000u);
        memcpy(page.Pixel(x, y), &px, 4);
      }
    }
    IOSurfaceUnlock(page.surface, 0, NULL);
    Frames out;
    auto *sink = &out;
    PBHMediaSession *full = [[PBHMediaSession alloc] initWithSid:@"f" bitrate:16000000 fps:60 maxPixels:0
                                                          output:^(NSString *, NSData *avcc, PBHFrameInfo info) {
                                                            sink->push_back({avcc, info});
                                                          }];
    full.fullColour = YES;
    [cast addSession:full];
    Spin(3, [&] { return out.size() >= 1; });
    CHECK(out.size() == 1 && out[0].second.keyframe);
    if (!out.empty()) {
      int off = ColumnsOff(out, 1, true);
      CHECK_CTX(off <= 25, std::to_string(off).c_str());
    }
    [cast stopAll];
  }
}

std::vector<CALayer *> gShown;

// page_surface.h: a surface put in a layer is reported (the host's own context never), found in its window, and hosted
// under one id.
void TestPageSurface() {
  CHECK(pbh::InstallSurfaceHook([](CALayer *layer) { gShown.push_back(layer); }));
  CHECK(pbh::InstallSurfaceHook(nullptr));  // once: the first stays
  PBHScreencast *cast = [[PBHScreencast alloc] initWithDevTools:[FakeChannel new]];
  Page page(cast);
  page.Size(64, 40);
  NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 32, 20) styleMask:NSWindowStyleMaskBorderless
                                                   backing:NSBackingStoreBuffered defer:YES];
  window.releasedWhenClosed = NO;
  window.contentView.wantsLayer = YES;
  CALayer *root = window.contentView.layer, *holder = [CALayer layer], *layer = [CALayer layer];
  PBHPageSurface *shown = [PBHPageSurface new];
  [shown show:layer scale:2];  // nothing in it yet
  CHECK(shown.contextId == 0 && !pbh::FindSurfaceLayer(root) && !pbh::FindSurfaceLayer(nil));
  layer.contents = (__bridge id)page.surface;
  CHECK(gShown.size() == 1 && gShown[0] == layer && !pbh::WindowOfLayer(layer));  // not in a window yet
  [holder addSublayer:layer];
  [root addSublayer:holder];
  CHECK(pbh::FindSurfaceLayer(root) == layer && pbh::WindowOfLayer(layer) == window);
  [shown show:layer scale:2];
  uint32_t ctx = shown.contextId;
  CHECK(ctx != 0 && shown.source == layer);
  // Chromium sizes its layer after the contents: the surface tells the size.
  CHECK(CGSizeEqualToSize(layer.bounds.size, CGSizeZero) && CGSizeEqualToSize(shown.size, CGSizeMake(32, 20)));
  layer.contents = (__bridge id)page.surface;  // new pixels
  [shown show:layer scale:2];
  CHECK(shown.contextId == ctx && gShown.size() == 2);
  page.Size(80, 60);
  layer.contents = (__bridge id)page.surface;  // resized
  [shown show:layer scale:2];
  CHECK(shown.contextId == ctx && gShown.size() == 3 && CGSizeEqualToSize(shown.size, CGSizeMake(40, 30)));
  // No surface: not reported.
  layer.contents = nil;
  CHECK(gShown.size() == 3 && !pbh::FindSurfaceLayer(root));
  gShown.clear();
}

// Pictures the rate can't carry (#1528): a smaller size instead of dropped frames, and the full one when the rate allows.
void TestDropsShrink() {
  Collector c;
  PBHMediaSession *s = [[PBHMediaSession alloc] initWithSid:@"d" bitrate:300000 fps:60 maxPixels:0 output:c.Block()];
  std::vector<CVPixelBufferRef> noise;
  uint32_t seed = 1;
  for (int i = 0; i < 4; i++) {
    CVPixelBufferRef pb = MakeBuffer(1280, 800, 0);
    CVPixelBufferLockBaseAddress(pb, 0);
    uint8_t *p = (uint8_t *)CVPixelBufferGetBaseAddress(pb);
    for (size_t n = 0; n < CVPixelBufferGetBytesPerRow(pb) * 800; n++) p[n] = (uint8_t)((seed = seed * 1664525 + 1013904223) >> 24);
    CVPixelBufferUnlockBaseAddress(pb, 0);
    noise.push_back(pb);
  }
  for (size_t i = 0; i < 180 && !(c.LastFor("d") && c.LastFor("d")->w < 1280); i++) {
    [s encode:noise[i % 4]];
    Spin(1.0 / 60);
  }
  const Out *last = c.LastFor("d");
  CHECK(last && last->w < 1280 && last->w * last->h <= pbh::DropGuard::kMinPixels && last->key);
  CHECK(s.maxPixels == 0);  // the viewer's own budget, which sizes the cast
  // At rest: whole again, its keyframe no larger than the plain rate makes it, and only once.
  [s rest];
  CHECK(s.resized);
  s.settling = YES;
  size_t rested = c.frames.size();
  [s encode:noise[0]];
  Spin(3, [&] { return c.frames.size() > rested && c.LastFor("d")->w == 1280; });
  CHECK(c.LastFor("d")->w == 1280 && c.LastFor("d")->key && !s.resized);
  [s rest];
  CHECK(!s.resized);
  s.settling = NO;
  // Moving again: small again.
  for (size_t i = 0; i < 60 && c.LastFor("d")->w == 1280; i++) {
    [s encode:noise[i % 4]];
    Spin(1.0 / 60);
  }
  CHECK(c.LastFor("d")->w < 1280);
  [s setRate:50000000 fps:60];
  size_t before = c.frames.size();
  [s encode:noise[0]];
  Spin(3, [&] { return c.frames.size() > before && c.LastFor("d")->w == 1280; });
  CHECK(c.LastFor("d")->w == 1280 && c.LastFor("d")->h == 800);
  for (CVPixelBufferRef pb : noise) CVPixelBufferRelease(pb);
  [s invalidate];
}

}  // namespace

int main() {
  @autoreleasepool {
    TestSessionBasics();
    TestSessionFinish();
    TestEncoderFailure();
    TestSessionLtrFilter();
    TestFanOut();
    TestResize();
    TestSixtyASecond();
    TestOpRunBesideSessions();
    TestLatestPaced();
    TestSettledPasses(NULL);
    TestSettledPasses(CGColorSpaceCreateWithName(kCGColorSpaceROMMRGB));
    TestPassesWaitForAHeldViewer();
    TestPassesBackOff();
    TestStills();
    TestColour();
    TestFullColour();
    TestSurfaceColours();
    TestPageSurface();
    TestDropsShrink();
  }
  return pbh_test::TestExit("media_session");
}
