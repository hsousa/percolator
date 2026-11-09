// Tests for media_session.h + screencast.h (#317) with the real VideoToolbox encoder and a fake DevTools channel: per
// viewer sessions (hold/dirty, maxPixels restart = keyframe, issued-LTR filter, invalidate vs finish), fan-out of one
// cast (first session starts, last stops, debounced restart on a bigger budget, still page fed from the cached frame,
// replace, held sessions skipped), the `screencast` op's run beside media sessions, acks of frames after a stop.
// Spins the main run loop (encoder output and paced acks hop to the main queue).
#import <CoreGraphics/CoreGraphics.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>

#include <functional>
#include <string>
#include <vector>

#import "../src/media_session.h"
#import "../src/screencast.h"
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
@end
@implementation FakeChannel
- (instancetype)init {
  if ((self = [super init])) {
    _methods = [NSMutableArray array];
    _params = [NSMutableArray array];
  }
  return self;
}
- (int)send:(NSString *)method params:(NSDictionary *)params {
  [_methods addObject:method];
  [_params addObject:params ? params : @{}];
  return (int)_methods.count;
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

// A Page.screencastFrame params object: a w x h JPEG of one shade, sessionId last (as Chromium writes it).
NSData *ScreencastFrame(int w, int h, uint8_t shade, int sessionId) {
  CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)w, (size_t)h, 8, 0, cs, (CGBitmapInfo)kCGImageAlphaNoneSkipFirst);
  CGContextSetRGBFillColor(ctx, shade / 255.0, 0.5, 1 - shade / 255.0, 1);
  CGContextFillRect(ctx, CGRectMake(0, 0, w, h));
  CGImageRef img = CGBitmapContextCreateImage(ctx);
  NSMutableData *jpeg = [NSMutableData data];
  CGImageDestinationRef dst = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)jpeg, CFSTR("public.jpeg"), 1, NULL);
  CGImageDestinationAddImage(dst, img, NULL);
  CGImageDestinationFinalize(dst);
  CFRelease(dst);
  CGImageRelease(img);
  CGContextRelease(ctx);
  CGColorSpaceRelease(cs);
  NSString *json = [NSString stringWithFormat:@"{\"data\":\"%@\",\"metadata\":{\"timestamp\":0},\"sessionId\":%d}",
                                              [jpeg base64EncodedStringWithOptions:0], sessionId];
  return [json dataUsingEncoding:NSUTF8StringEncoding];
}

struct Out {
  std::string sid;
  bool key = false;
  int w = 0, h = 0;
  uint64_t ltr = 0;
};

struct Collector {
  std::vector<Out> frames;
  PBHMediaOutput Block() {
    Collector *me = this;
    return ^(NSString *sid, NSData *avcc, PBHFrameInfo info) {
      (void)avcc;
      me->frames.push_back({sid.UTF8String, (bool)info.keyframe, info.width, info.height, info.ltr});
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
    FakeChannel *ch = [FakeChannel new];
    PBHScreencast *cast = [[PBHScreencast alloc] initWithDevTools:ch];
    cast.restartDelay = 0.05;
    Collector c;
    NSSize page = NSMakeSize(640, 400);
    CHECK(!cast.casting && [cast removeSession:@"nope"] == NO && ![cast encodeLatestFor:@"nope"]);
    // First session: the cast starts at once at its budget (page fits: page size).
    [cast addSession:Session(c, @"a", 640 * 400) pagePixels:page];
    CHECK(cast.casting && cast.sessionCount == 1 && [ch count:@"Page.startScreencast"] == 1);
    CHECK([[ch last:@"Page.startScreencast"][@"maxWidth"] intValue] == 640);
    // No frame yet: nothing to re-encode.
    CHECK(![cast encodeLatestFor:@"a"]);
    [cast frame:ScreencastFrame(640, 400, 10, 7)];
    Spin(3, [&] { return c.CountFor("a") >= 1; });
    CHECK(c.CountFor("a") == 1 && c.LastFor("a")->key && c.LastFor("a")->w == 640);
    Spin(0.1);
    CHECK([ch count:@"Page.screencastFrameAck"] == 1 && [[ch last:@"Page.screencastFrameAck"][@"sessionId"] intValue] == 7);
    // A second, smaller viewer on a still page: fed the cached frame at once (no new screencast frame), scaled to its
    // own budget; the cast box stays (no restart).
    [cast addSession:Session(c, @"b", 320 * 200) pagePixels:NSZeroSize];
    Spin(3, [&] { return c.CountFor("b") >= 1; });
    CHECK(c.CountFor("b") == 1 && c.LastFor("b")->key && c.LastFor("b")->w == 320);
    Spin(0.1);
    CHECK([ch count:@"Page.startScreencast"] == 1 && [ch count:@"Page.stopScreencast"] == 0);
    // Keyframe on a still page: from the cached frame.
    PBHMediaSession *a = [cast sessionNamed:@"a"];
    [a requestKeyframe];
    CHECK([cast encodeLatestFor:@"a"]);
    Spin(3, [&] { return c.CountFor("a") >= 2; });
    CHECK(c.CountFor("a") == 2 && c.LastFor("a")->key);
    // One new frame: every session encodes it; a held one only marks itself dirty.
    [cast sessionNamed:@"b"].held = YES;
    size_t a0 = c.CountFor("a"), b0 = c.CountFor("b");
    [cast frame:ScreencastFrame(640, 400, 60, 8)];
    Spin(3, [&] { return c.CountFor("a") > a0; });
    Spin(0.2);
    CHECK(c.CountFor("a") == a0 + 1 && c.CountFor("b") == b0 && [cast sessionNamed:@"b"].dirty);
    // Release with dirty: the caller re-encodes the latest frame for it alone.
    [cast sessionNamed:@"b"].held = NO;
    CHECK([cast encodeLatestFor:@"b"]);
    Spin(3, [&] { return c.CountFor("b") > b0; });
    CHECK(c.CountFor("b") == b0 + 1 && c.CountFor("a") == a0 + 1 && ![cast sessionNamed:@"b"].dirty);
    // Bigger budgets in a burst: one debounced restart at the largest box (still the page size: never upscaled).
    [cast addSession:Session(c, @"c", 1280 * 800) pagePixels:NSMakeSize(1280, 800)];
    [cast addSession:Session(c, @"d", 1280 * 800) pagePixels:NSZeroSize];
    CHECK([ch count:@"Page.startScreencast"] == 1);
    Spin(0.5);
    CHECK([ch count:@"Page.startScreencast"] == 2 && [ch count:@"Page.stopScreencast"] == 1);
    CHECK([[ch last:@"Page.startScreencast"][@"maxWidth"] intValue] == 1280);
    // Removing a session that does not change the box: no restart. Removing all but a small one: one restart, smaller.
    CHECK([cast removeSession:@"d"]);
    Spin(0.2);
    CHECK([ch count:@"Page.startScreencast"] == 2);
    CHECK([cast removeSession:@"c"] && [cast removeSession:@"a"]);
    Spin(0.3);
    CHECK([ch count:@"Page.startScreencast"] == 3 && cast.casting && cast.sessionCount == 1);
    CHECK([[ch last:@"Page.startScreencast"][@"maxWidth"] intValue] < 1280);
    // A removed session never gets another frame.
    size_t aGone = c.CountFor("a");
    [cast frame:ScreencastFrame(640, 400, 120, 9)];
    Spin(3, [&] { return c.CountFor("b") > b0 + 1; });
    Spin(0.2);
    CHECK(c.CountFor("a") == aGone && cast.casting);
    // Replace: the same sid again invalidates the old session (silent), the new one is fed.
    PBHMediaSession *oldB = [cast sessionNamed:@"b"];
    [cast addSession:Session(c, @"b", 320 * 200) pagePixels:NSZeroSize];
    CHECK(oldB.invalidated && cast.sessionCount == 1 && [cast sessionNamed:@"b"] != oldB);
    // Last session gone: the cast stops at once (no debounce), the cached frame goes.
    int stops = [ch count:@"Page.stopScreencast"];
    CHECK([cast removeSession:@"b"] && !cast.casting && [ch count:@"Page.stopScreencast"] == stops + 1);
    // A frame arriving after the stop is still acked (else a restarted cast stalls), and encodes nothing.
    size_t total = c.frames.size();
    int acks = [ch count:@"Page.screencastFrameAck"];
    [cast frame:ScreencastFrame(640, 400, 200, 11)];
    Spin(0.3);
    CHECK([ch count:@"Page.screencastFrameAck"] == acks + 1 && c.frames.size() == total);
    // A pending debounced restart is void after the stop.
    Spin(0.2);
    CHECK([ch count:@"Page.startScreencast"] == 3);
    // Starting again: at once; no stale cached frame (encodeLatestFor has nothing until a new frame).
    [cast addSession:Session(c, @"e", 640 * 400) pagePixels:NSZeroSize];
    CHECK(cast.casting && [ch count:@"Page.startScreencast"] == 4 && ![cast encodeLatestFor:@"e"]);
    [cast stopAll];
    CHECK(!cast.casting && cast.sessionCount == 0);
  }
  Spin(0.5);
  CHECK(PBHScreencast.liveCount == casts0);
  CHECK(PBHMediaSession.liveCount == sessions0);
}

void TestResizeRestart() {
  FakeChannel *ch = [FakeChannel new];
  PBHScreencast *cast = [[PBHScreencast alloc] initWithDevTools:ch];
  cast.restartDelay = 0.05;
  Collector c;
  [cast addSession:Session(c, @"r", 640 * 400) pagePixels:NSMakeSize(640, 400)];
  // A live resize: many sizes, one restart once it settles.
  for (int i = 1; i <= 5; i++) [cast resize:NSMakeSize(640 + 10 * i, 400)];
  CHECK([ch count:@"Page.startScreencast"] == 1);
  Spin(0.4);
  CHECK([ch count:@"Page.startScreencast"] == 2 && [ch count:@"Page.stopScreencast"] == 1);
  // Same size: nothing.
  [cast resize:NSMakeSize(690, 400)];
  Spin(0.2);
  CHECK([ch count:@"Page.startScreencast"] == 2);
  [cast stopAll];
}

void TestOpRunBesideSessions() {
  FakeChannel *ch = [FakeChannel new];
  PBHScreencast *cast = [[PBHScreencast alloc] initWithDevTools:ch];
  cast.restartDelay = 0.05;
  int opFrames = 0;
  int *opp = &opFrames;
  cast.onFrame = ^(NSData *, PBHFrameInfo) {
    (*opp)++;
  };
  // The op alone: as before #317 (stats, summary).
  [cast startWithPixels:NSMakeSize(640, 400) maxW:640 maxH:400];
  CHECK(cast.casting && [ch count:@"Page.startScreencast"] == 1);
  [cast frame:ScreencastFrame(640, 400, 30, 1)];
  Spin(3, [&] { return opFrames >= 1; });
  CHECK(opFrames == 1 && [[cast stats][@"frames_encoded"] intValue] == 1);
  // A media session joins: both get the next frame; the op's frames never reach the session's output.
  Collector c;
  [cast addSession:Session(c, @"m", 640 * 400) pagePixels:NSZeroSize];
  Spin(3, [&] { return c.CountFor("m") >= 1; });  // fed the cached frame
  [cast frame:ScreencastFrame(640, 400, 90, 2)];
  Spin(3, [&] { return opFrames >= 2 && c.CountFor("m") >= 2; });
  CHECK(opFrames == 2 && c.CountFor("m") == 2 && c.CountFor("op") == 0);
  // Op stop: summary, the cast goes on for the session.
  NSMutableArray *got = [NSMutableArray array];
  [cast stop:^(NSDictionary *s) {
    [got addObject:s];
  }];
  Spin(2, [&] { return got.count > 0; });
  NSDictionary *summary = got.firstObject;
  CHECK(summary && [summary[@"frames_encoded"] intValue] == 2 && [summary[@"limit"] isEqualToString:@"640x400"]);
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
  // The op restarts while casting (op asks again): restart at once.
  [cast startWithPixels:NSMakeSize(640, 400) maxW:320 maxH:200];
  int starts = [ch count:@"Page.startScreencast"];
  [cast startWithPixels:NSMakeSize(640, 400) maxW:640 maxH:400];
  CHECK([ch count:@"Page.startScreencast"] == starts + 1);
  // With a media viewer watching: the op asking again with the same box restarts nothing; a box that changes the
  // cast restarts it (at once).
  Collector c2;
  [cast addSession:Session(c2, @"w", 320 * 200) pagePixels:NSZeroSize];
  Spin(0.2);
  starts = [ch count:@"Page.startScreencast"];
  int stops = [ch count:@"Page.stopScreencast"];
  [cast startWithPixels:NSMakeSize(640, 400) maxW:640 maxH:400];
  Spin(0.2);
  CHECK([ch count:@"Page.startScreencast"] == starts && [ch count:@"Page.stopScreencast"] == stops);
  [cast startWithPixels:NSMakeSize(640, 400) maxW:400 maxH:250];
  CHECK([ch count:@"Page.startScreencast"] == starts + 1 && [[ch last:@"Page.startScreencast"][@"maxWidth"] intValue] == 400);
  [cast stop:nil];
  Spin(0.1);
  CHECK(cast.casting);  // the viewer keeps it
  [cast removeSession:@"w"];
  CHECK(!cast.casting);
}

// encodeLatestFor: (keyframe/refresh/hold release from control lines) is paced per session like the fan-out: a burst
// of asks = the first at once + one deferred, never one encode per ask.
void TestLatestPaced() {
  FakeChannel *ch = [FakeChannel new];
  PBHScreencast *cast = [[PBHScreencast alloc] initWithDevTools:ch];
  Collector c;
  [cast addSession:Session(c, @"p", 320 * 200) pagePixels:NSMakeSize(320, 200)];
  [cast frame:ScreencastFrame(320, 200, 50, 1)];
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

}  // namespace

int main() {
  @autoreleasepool {
    TestSessionBasics();
    TestSessionFinish();
    TestEncoderFailure();
    TestSessionLtrFilter();
    TestFanOut();
    TestResizeRestart();
    TestOpRunBesideSessions();
    TestLatestPaced();
  }
  return pbh_test::TestExit("media_session");
}
