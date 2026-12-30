// Screencast -> pixel buffers -> H.264 sessions, with measurements (spike #315 screencast.mm, #322, #317). See
// screencast.h. Differences from the spike: no Annex B / summary files (PCEF_CAST_DIR); the op's summary goes to stop's
// callback; one cast fans out to per-viewer encoder sessions (#317); JPEG quality is settable.
#import "screencast.h"

#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#include <stdlib.h>
#include <sys/resource.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <vector>

#include "args.h"
#include "cast_frame.h"
#include "media_channel.h"

static double cpuSeconds() {
  struct rusage r;
  getrusage(RUSAGE_SELF, &r);
  return (double)r.ru_utime.tv_sec + r.ru_utime.tv_usec / 1e6 + (double)r.ru_stime.tv_sec + r.ru_stime.tv_usec / 1e6;
}

static double pct(std::vector<double> v, double p) {
  if (v.empty()) return 0;
  std::sort(v.begin(), v.end());
  size_t i = (size_t)std::min<double>((double)(v.size() - 1), std::max(0.0, std::ceil(p * (double)v.size()) - 1));
  return v[i];
}

// The screencast's session id, found without parsing the message (which carries the whole JPEG as base64): Chromium
// writes it last, so only the last 256 bytes are scanned.
static NSNumber *sessionIdOf(NSData *raw) {
  const char *p = (const char *)raw.bytes;
  size_t n = raw.length, from = n > 256 ? n - 256 : 0;
  static const char key[] = "\"sessionId\":";
  const char *hit = NULL;
  for (size_t i = from; i + sizeof key - 1 <= n; i++) {
    if (memcmp(p + i, key, sizeof key - 1) == 0) hit = p + i + sizeof key - 1;
  }
  if (!hit) {  // not where expected: parse it all (slow, but right)
    NSDictionary *m = [NSJSONSerialization JSONObjectWithData:raw options:0 error:nil];
    id s = [m isKindOfClass:NSDictionary.class] ? m[@"sessionId"] : nil;
    return [s isKindOfClass:NSNumber.class] ? s : nil;
  }
  return @(strtol(hit, NULL, 10));
}

// Latency samples kept per interval: a uniform reservoir, so a long cast's percentiles stay representative in bounded
// memory.
static const size_t kLagSamples = 4096;

// What one interval (a second, or the whole run) counted.
struct Tally {
  int captured = 0, decoded = 0, encoded = 0, keyframes = 0, decodeErrors = 0;
  double jpegBytes = 0, decodeMs = 0, encodeMs = 0, encodedBytes = 0;
  std::vector<double> lagMs;  // screencast frame timestamp -> pixel buffer ready
  long lagSeen = 0;
  double since = 0, cpu0 = 0;
  void reset() {
    *this = Tally();
    since = CACurrentMediaTime();
    cpu0 = cpuSeconds();
  }
  void addLag(double v) {
    lagSeen++;
    if (lagMs.size() < kLagSamples) {
      lagMs.push_back(v);
    } else {
      long j = (long)arc4random_uniform((uint32_t)std::min<long>(lagSeen, UINT32_MAX));
      if (j < (long)kLagSamples) lagMs[(size_t)j] = v;
    }
  }
};

// One run of the `screencast` op, start to stop: its session (sid "op") and run totals. Frames still in flight when it
// stops land here, never in the next run (stop's summary holds this object until they are out).
@interface PBHCastRun : NSObject {
 @public
  PBHMediaSession *session;
  Tally run;
  int encW, encH;
  int ticks;
  int maxW, maxH;
}
@property(nonatomic, copy) NSString *label;
@end

@implementation PBHCastRun
// Main queue (the encoder hops there).
- (void)encoded:(NSData *)avcc info:(PBHFrameInfo)info {
  run.encoded++;
  run.encodeMs += (double)(info.encodedMicros - info.ptsMicros) / 1000.0;
  run.encodedBytes += (double)avcc.length;
  if (info.keyframe) run.keyframes++;
  encW = info.width;
  encH = info.height;
}
@end

@implementation PBHScreencast {
  id<PBHCastChannel> dt_;
  dispatch_queue_t queue_;
  // Decode queue, two frames at once: under @synchronized(self).
  CVPixelBufferPoolRef pool_;
  int poolW_, poolH_;
  CGColorSpaceRef space_, drawSpace_;  // the page's, and the one frames are drawn in (equal = pixels copied as they are)
  BOOL p3_;                            // drawSpace_ is said to be Display P3 in the stream, else sRGB
  // Main thread.
  NSSize px_;
  int maxW_, maxH_;  // the live cast box
  CFTimeInterval lastAck_;
  int decoding_;  // frames being decoded, at most kDecodes
  uint64_t submitted_, delivered_;  // a frame that comes out after a newer one is dropped
  NSData *pending_;
  CVPixelBufferRef frame_;
  CFTimeInterval lastEncode_;
  BOOL dirty_, scheduled_;
  NSTimer *ticker_;
  Tally sec_;
  PBHCastRun *cur_;  // the op's run, nil when it is not running
  NSMutableDictionary<NSString *, PBHMediaSession *> *sessions_;
  pbh::CastSizer sizer_;
  std::pair<int, int> opBox_;  // {0,0}: the op is not running
  BOOL pageResized_;           // a restart is due for the page size even if the box stays
  int jpegW_, jpegH_, frameW_, frameH_;
  BOOL png_;                    // the running cast's format
  uint64_t restartGen_;
  // Bumped on every start and stop: a decode begun under another cast is dropped.
  uint64_t castGen_;
  uint32_t content_;         // which picture frame_ is (0 = none yet); grows for the life of the cast
  CFTimeInterval changedAt_;  // of content_
  CFTimeInterval settleFrom_;  // last change or recovery encode: passes start settleDelay later
  BOOL settleScheduled_, stillScheduled_, capturing_;
  pbh::StillPacer pacer_;
  pbh::StillPacer passPacer_;  // the same for the passes: a blinking caret must not keep every encoder busy
}

// The largest channel error when `space`'s pixels are read as `as`.
static int WorstError(CGColorSpaceRef space, CGColorSpaceRef as) {
  static const uint8_t in[] = {255, 0, 0, 0, 0, 255, 0, 0, 0, 0, 255, 0, 64, 64, 64, 0, 128, 128, 128, 0, 200, 120, 60, 0, 60, 120, 200, 0};
  constexpr size_t n = sizeof in / 4;
  uint8_t out[sizeof in] = {};
  CGDataProviderRef data = CGDataProviderCreateWithData(NULL, in, sizeof in, NULL);
  CGImageRef img = CGImageCreate(n, 1, 8, 32, sizeof in, space, (CGBitmapInfo)kCGImageAlphaNoneSkipLast, data, NULL, false, kCGRenderingIntentDefault);
  CGContextRef ctx = CGBitmapContextCreate(out, n, 1, 8, sizeof out, as, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
  int worst = 255;
  if (img && ctx) {
    CGContextDrawImage(ctx, CGRectMake(0, 0, n, 1), img);
    worst = 0;
    for (size_t i = 0; i < sizeof in; i++) {
      if (i % 4 != 3) worst = std::max(worst, std::abs(out[i] - in[i]));
    }
  }
  CGContextRelease(ctx);
  CGImageRelease(img);
  CGDataProviderRelease(data);
  return worst;
}

static BOOL SamePixels(CVPixelBufferRef a, CVPixelBufferRef b) {
  size_t w = CVPixelBufferGetWidth(a), h = CVPixelBufferGetHeight(a);
  if (w != CVPixelBufferGetWidth(b) || h != CVPixelBufferGetHeight(b)) return NO;
  CVPixelBufferLockBaseAddress(a, kCVPixelBufferLock_ReadOnly);
  CVPixelBufferLockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
  const char *pa = static_cast<const char *>(CVPixelBufferGetBaseAddress(a)), *pb = static_cast<const char *>(CVPixelBufferGetBaseAddress(b));
  size_t ra = CVPixelBufferGetBytesPerRow(a), rb = CVPixelBufferGetBytesPerRow(b);
  BOOL same = YES;
  for (size_t y = 0; same && y < h; y++) same = memcmp(pa + y * ra, pb + y * rb, w * 4) == 0;
  CVPixelBufferUnlockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
  CVPixelBufferUnlockBaseAddress(a, kCVPixelBufferLock_ReadOnly);
  return same;
}

static std::atomic<NSInteger> gLiveCasts{0};

+ (NSInteger)liveCount {
  return gLiveCasts.load();
}

- (instancetype)initWithDevTools:(id<PBHCastChannel>)devtools {
  if ((self = [super init])) {
    gLiveCasts++;
    dt_ = devtools;
    queue_ = dispatch_queue_create("dev.percolator.browser-host.screencast",
                                   dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_CONCURRENT, QOS_CLASS_USER_INTERACTIVE, 0));
    _bitrate = 4000000;
    _quality = 85;
    _label = @"cast";
    _restartDelay = 0.15;
    _settleDelay = pbh::kSettleDelay;
    sessions_ = [NSMutableDictionary dictionary];
  }
  return self;
}

- (void)dealloc {
  gLiveCasts--;
  if (frame_) CVPixelBufferRelease(frame_);
  if (pool_) CVPixelBufferPoolRelease(pool_);
  CGColorSpaceRelease(space_);
  CGColorSpaceRelease(drawSpace_);
  for (PBHMediaSession *s in sessions_.allValues) [s invalidate];
  if (cur_) [cur_->session invalidate];
}

- (void)sendStart {
  double w = px_.width, h = px_.height;
  int mw = maxW_, mh = maxH_;
  if (w >= 1 && h >= 1) {
    // Fit inside the pixel budget, keeping the page's aspect.
    double k = std::min(1.0, std::min(maxW_ / w, maxH_ / h));
    mw = (int)ceil(w * k);
    mh = (int)ceil(h * k);
  } else {
    // No page size yet: the budget itself. Never 0, which Chromium reads as "unconstrained".
    PBHLogNS(@"cast %@ page size %.0fx%.0f unknown, using the limit", self.label, w, h);
  }
  mw = std::clamp(mw, 1, 4096);
  mh = std::clamp(mh, 1, 4096);
  PBHLogNS(@"cast %@ start page %.0fx%.0f px, limit %dx%d -> maxWidth %d maxHeight %d", self.label, w, h, maxW_, maxH_, mw,
           mh);
  png_ = [self wantsLossless];
  [dt_ send:@"Page.startScreencast"
      params:@{
        @"format" : png_ ? @"png" : @"jpeg",
        @"quality" : @(std::clamp(self.quality, 1, 100)),
        @"maxWidth" : @(mw),
        @"maxHeight" : @(mh),
        @"everyNthFrame" : @1
      }];
}

- (BOOL)wantsLossless {
  if (cur_ && _lossless) return YES;
  for (PBHMediaSession *s in sessions_.allValues) {
    if (s.fullColour) return YES;
  }
  return NO;
}

#pragma mark Cast size

- (std::vector<double>)budgets {
  std::vector<double> b;
  for (PBHMediaSession *s in sessions_.allValues) {
    // maxPixels 0 = the cast's own size: as much as the encoder takes.
    b.push_back(s.maxPixels > 0 ? s.maxPixels : pbh::kMaxCastArea);
  }
  return b;
}

// The wanted box changed (sessions, op, page): start, stop, or restart (at once: `now`, else debounced).
- (void)updateCast:(BOOL)now {
  [self updateCast:now restartSame:now];
}

// restartSame: the box is unchanged but the caller wants a restart anyway (the op re-asking).
- (void)updateCast:(BOOL)now restartSame:(BOOL)restartSame {
  std::pair<int, int> box = pbh::CastBox([self budgets], opBox_, px_.width, px_.height);
  switch (sizer_.Update(box)) {
    case pbh::CastSizer::Act::Start:
      [self beginCast];
      break;
    case pbh::CastSizer::Act::Stop:
      [self endCast];
      break;
    case pbh::CastSizer::Act::Schedule:
      if (now) {
        [self fireRestart];
      } else {
        [self scheduleRestart];
      }
      break;
    case pbh::CastSizer::Act::None:
      if (_casting && (restartSame || png_ != [self wantsLossless])) [self restartAt:sizer_.live()];
      break;
  }
}

- (void)scheduleRestart {
  uint64_t gen = ++restartGen_;
  __weak PBHScreencast *weak = self;
  // Debounced: a live resize sends many sizes, sessions come and go in bursts.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(self.restartDelay * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   PBHScreencast *s = weak;
                   if (!s || !s->_casting || s->restartGen_ != gen) return;
                   [s fireRestart];
                 });
}

- (void)fireRestart {
  restartGen_++;
  std::optional<std::pair<int, int>> box = sizer_.Fire();
  if (box) {
    [self restartAt:*box];
  } else if (pageResized_ && _casting) {
    [self restartAt:sizer_.live()];
  }
  pageResized_ = NO;
}

- (void)restartAt:(std::pair<int, int>)box {
  maxW_ = box.first;
  maxH_ = box.second;
  [dt_ send:@"Page.stopScreencast" params:nil];
  [self sendStart];
}

- (void)beginCast {
  std::pair<int, int> box = sizer_.live();
  maxW_ = box.first;
  maxH_ = box.second;
  _casting = YES;
  castGen_++;
  pageResized_ = NO;
  sec_.reset();
  __weak PBHScreencast *weak = self;
  ticker_ = [NSTimer scheduledTimerWithTimeInterval:1.0
                                            repeats:YES
                                              block:^(NSTimer *) {
                                                [weak tick];
                                              }];
  [self sendStart];
}

- (void)endCast {
  _casting = NO;
  castGen_++;
  restartGen_++;
  pageResized_ = NO;
  [ticker_ invalidate];
  ticker_ = nil;
  [dt_ send:@"Page.stopScreencast" params:nil];
  // Nothing of this cast may reach the next one: a decode in flight is dropped by castGen_, and the frame waiting for
  // its encode slot goes.
  dirty_ = NO;
  pending_ = nil;
  if (frame_) CVPixelBufferRelease(frame_);
  frame_ = NULL;
  PBHLogNS(@"cast %@ stopped (no session left)", self.label);
}

#pragma mark The op's run

- (void)startWithPixels:(NSSize)px maxW:(int)maxW maxH:(int)maxH {
  px_ = px;
  opBox_ = {std::max(1, maxW), std::max(1, maxH)};
  BOOL fresh = !cur_;
  if (fresh) {
    PBHCastRun *r = [PBHCastRun new];
    r.label = self.label;
    // Weak both ways: a screencast or run dropped without a stop is freed (the encoder holds this block).
    __weak PBHScreencast *weak = self;
    __weak PBHCastRun *wr = r;
    r->session = [[PBHMediaSession alloc] initWithSid:@"op"
                                              bitrate:self.bitrate
                                                  fps:60
                                            maxPixels:0
                                               output:^(NSString *, NSData *avcc, PBHFrameInfo info) {
                                                 PBHCastRun *run = wr;
                                                 if (!run) return;
                                                 [run encoded:avcc info:info];
                                                 PBHScreencast *s = weak;
                                                 if (s && s->cur_ == run) [s countEncoded:avcc info:info];
                                               }];
    r->run.reset();
    cur_ = r;
  }
  cur_->maxW = opBox_.first;
  cur_->maxH = opBox_.second;
  BOOL was = _casting;
  // The op asking again restarts the cast at once (as before #317) only while no media session watches it; with
  // viewers only a changed cast box restarts it (at once), never the same box.
  [self updateCast:YES restartSame:sessions_.count == 0];
  // A still page sends no new frame: the run starts from the latest one.
  if (fresh && was && frame_) [cur_->session encode:frame_];
}

- (void)resize:(NSSize)px {
  if (NSEqualSizes(px, px_)) return;
  px_ = px;
  if (!_casting) return;
  pageResized_ = YES;
  std::pair<int, int> box = pbh::CastBox([self budgets], opBox_, px_.width, px_.height);
  if (sizer_.Update(box) == pbh::CastSizer::Act::Stop) {  // cannot happen (a box is wanted while casting); be safe
    [self endCast];
    return;
  }
  [self scheduleRestart];
}

- (void)requestKeyframe {
  if (!cur_) return;
  [cur_->session requestKeyframe];
  PBHLogNS(@"cast %@ keyframe requested", self.label);
}

#pragma mark Media sessions

- (NSUInteger)sessionCount {
  return sessions_.count;
}

- (PBHMediaSession *)sessionNamed:(NSString *)sid {
  return sid ? sessions_[sid] : nil;
}

- (void)addSession:(PBHMediaSession *)session pagePixels:(NSSize)px {
  if (!session.sid) return;
  if (px.width > 0 && px.height > 0) px_ = px;
  PBHMediaSession *old = sessions_[session.sid];
  if (old && old != session) [old invalidate];
  sessions_[session.sid] = session;
  BOOL was = _casting;
  [self updateCast:NO];
  if (was && frame_) {
    [session encode:frame_ content:content_];
    [self settle:session];
    [self scheduleStill];
  }
  PBHLogNS(@"cast %@ session %@ added (%lu, budget %d px)", self.label, session.sid, (unsigned long)sessions_.count,
           session.maxPixels);
}

- (BOOL)removeSession:(NSString *)sid {
  PBHMediaSession *s = sid ? sessions_[sid] : nil;
  if (!s) return NO;
  [s invalidate];
  [sessions_ removeObjectForKey:sid];
  [self updateCast:NO];
  PBHLogNS(@"cast %@ session %@ removed (%lu left)", self.label, sid, (unsigned long)sessions_.count);
  return YES;
}

// Paced like the fan-out (one frame per 1/60 s per session): control lines (keyframe/refresh/hold release) never push
// a session past the encode limit. Too soon = one deferred re-encode at the session's next slot, skipped when a fan-out
// frame reached the session first (it carried the request).
- (BOOL)encodeLatestFor:(NSString *)sid {
  PBHMediaSession *s = [self sessionNamed:sid];
  if (!s || !frame_ || !_casting) return NO;
  CFTimeInterval now = CACurrentMediaTime(), wait = s.lastEncodeAt + 1.0 / 60 - now;
  if (wait <= 0) {
    [self encodeLatest:s];
    return YES;
  }
  if (s.latestPending) return YES;
  s.latestPending = YES;
  __weak PBHScreencast *weak = self;
  __weak PBHMediaSession *ws = s;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    PBHScreencast *c = weak;
    PBHMediaSession *m = ws;
    if (!m) return;
    m.latestPending = NO;
    if (!c || c->sessions_[m.sid] != m || !c->frame_ || !c->_casting || m.lastEncodeAt > now) return;
    [c encodeLatest:m];
  });
  return YES;
}

// The latest frame again: a new picture or a recovery (keyframe, refresh) starts the settled passes over; a held session's
// skipped pass only resumes the ones left (else a slow viewer's hold and release would never end).
- (void)encodeLatest:(PBHMediaSession *)s {
  BOOL fresh = s.recoveryAsked || s.lastContent != content_;
  if (fresh) s.settling = NO;
  [self encodeSame:s];
  if (fresh) {
    [self settle:s];
  } else if (s.passesLeft > 0) {
    [self scheduleSettle];
  }
}

// The picture on screen once more. At another size the viewer loses its still: it gets a new one.
- (void)encodeSame:(PBHMediaSession *)s {
  BOOL again = s.resized && !s.held && s.stillContent == content_;
  [s encode:frame_ content:content_];
  if (!again) return;
  s.stillContent = 0;
  [self scheduleStill];
}

#pragma mark Settled page

- (void)settle:(PBHMediaSession *)s {
  s.passesLeft = pbh::kSettlePasses;
  settleFrom_ = CACurrentMediaTime();
  [self scheduleSettle];
}

- (double)passDelay {
  return _settleDelay + passPacer_.delay() - pbh::StillPacer::kStillDelay;
}

- (void)scheduleSettle {
  if (settleScheduled_) return;
  [self scheduleSettleIn:[self passDelay]];
}

- (void)scheduleSettleIn:(double)delay {
  settleScheduled_ = YES;
  __weak PBHScreencast *weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    PBHScreencast *s = weak;
    if (!s) return;
    s->settleScheduled_ = NO;
    [s settlePass];
  });
}

- (void)settlePass {
  if (!_casting || !frame_) return;
  double left = settleFrom_ + [self passDelay] - CACurrentMediaTime();
  if (left > 0.001) return [self scheduleSettleIn:left];
  passPacer_.Captured(changedAt_);
  BOOL more = NO;
  for (PBHMediaSession *s in sessions_.allValues) {
    if (s.passesLeft <= 0) continue;
    if (s.held) {
      [s encode:frame_ content:content_];  // only marks it dirty: encodeLatest: goes on with the passes left
      continue;
    }
    s.passesLeft--;
    [s rest];
    s.settling = YES;
    [self encodeSame:s];
    if (s.passesLeft > 0) more = YES;
  }
  if (more) [self scheduleSettleIn:pbh::kSettlePassInterval];
}

- (BOOL)wantsStill {
  if (!_casting || !frame_ || !_onStill) return NO;
  for (PBHMediaSession *s in sessions_.allValues) {
    if (s.stills && s.stillContent != content_) return YES;
  }
  return NO;
}

- (void)scheduleStill {
  if (stillScheduled_ || capturing_ || ![self wantsStill]) return;
  stillScheduled_ = YES;
  double left = std::max(0.0, changedAt_ + pacer_.delay() - CACurrentMediaTime());
  __weak PBHScreencast *weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(left * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    PBHScreencast *s = weak;
    if (!s) return;
    s->stillScheduled_ = NO;
    if (s->changedAt_ + s->pacer_.delay() - CACurrentMediaTime() > 0.001) return [s scheduleStill];
    [s captureStill];
  });
}

- (void)captureStill {
  if (capturing_ || ![self wantsStill]) return;
  uint32_t content = content_;
  uint64_t gen = castGen_;
  dispatch_queue_t queue = queue_;
  __weak PBHScreencast *weak = self;
  capturing_ = [dt_ send:@"Page.captureScreenshot"
                  params:@{@"format" : @"png"}
               sessionId:nil
                    then:^(BOOL ok, NSData *json) {
                      dispatch_async(queue, ^{
                        NSDictionary *d = ok && json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
                        NSString *b64 = [d isKindOfClass:NSDictionary.class] && [d[@"data"] isKindOfClass:NSString.class] ? d[@"data"] : nil;
                        NSData *png = b64 ? [[NSData alloc] initWithBase64EncodedString:b64 options:0] : nil;
                        dispatch_async(dispatch_get_main_queue(), ^{
                          [weak captured:png content:content cast:gen];
                        });
                      });
                    }] != 0;
}

- (void)captured:(NSData *)png content:(uint32_t)content cast:(uint64_t)gen {
  capturing_ = NO;
  // The page changed (or the cast ended) while it was taken: the next settled picture gets its own.
  if (!_casting || gen != castGen_ || content != content_) {
    pacer_.Captured(changedAt_);
    pacer_.Changed(changedAt_);
    return [self scheduleStill];
  }
  std::optional<std::pair<int, int>> size = pbh::PngSize(std::string_view(static_cast<const char *>(png.bytes), png.length));
  if (!size) PBHLogNS(@"cast %@ no still (%lu bytes)", self.label, (unsigned long)png.length);
  pacer_.Captured(CACurrentMediaTime());
  for (PBHMediaSession *s in sessions_.allValues) {
    if (!s.stills || s.stillContent == content_) continue;
    s.stillContent = content_;  // also when it failed: once per picture
    if (size && _onStill) _onStill(s.sid, png, size->first, size->second, content_);
  }
}

- (void)stopAll {
  for (PBHMediaSession *s in sessions_.allValues) [s invalidate];
  [sessions_ removeAllObjects];
  if (cur_) {
    [cur_->session invalidate];
    cur_ = nil;
  }
  opBox_ = {0, 0};
  if (_casting) [self endCast];
  sizer_.Reset();
}

#pragma mark Frames

// Each ack gets its own 1/60 s slot: Chromium captures (and JPEG-encodes) the next frame only after an ack and keeps
// more than one in flight, so this caps its work at 60 a second on a 120 Hz display.
- (void)ack:(NSNumber *)sid {
  CFTimeInterval now = CACurrentMediaTime(), at = std::max(now, lastAck_ + 1.0 / 60);
  lastAck_ = at;
  id<PBHCastChannel> dt = dt_;
  // Never sent from here, even when due now: this runs inside CEF's DevTools observer callback, and sending from it
  // re-enters Chromium's observer list (logged as an observer_list.h reentrancy check failure).
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(std::max(0.0, at - now) * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   // Even if the screencast stopped since (kept from the spike; measured #317 review: skipping these
                   // acks did not stall a restarted cast, so harmless either way).
                   [dt send:@"Page.screencastFrameAck" params:@{@"sessionId" : sid}];
                 });
}

- (void)frame:(NSData *)raw {
  if (NSNumber *sid = sessionIdOf(raw)) [self ack:sid];
  if (!_casting) return;
  sec_.captured++;
  if (cur_) cur_->run.captured++;
  [self submit:raw];
}

// Two at once: one alone (13 ms at 2560x1600) holds a dense page under 60 frames a second and makes each wait for the last.
static const int kDecodes = 2;

// The picture and the rest of a Page.screencastFrame's params.
static NSData *PictureOf(NSData *raw, NSDictionary **rest) {
  if (auto m = pbh::SplitCastMessage(std::string_view(static_cast<const char *>(raw.bytes), raw.length))) {
    NSData *b64 = [NSData dataWithBytesNoCopy:const_cast<char *>(m->base64.data()) length:m->base64.size() freeWhenDone:NO];
    if (NSData *picture = [[NSData alloc] initWithBase64EncodedData:b64 options:0]) {
      id d = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:m->rest.data() length:m->rest.size()] options:0 error:nil];
      *rest = [d isKindOfClass:NSDictionary.class] ? d : nil;
      return picture;
    }
  }
  id d = [NSJSONSerialization JSONObjectWithData:raw options:0 error:nil];
  *rest = [d isKindOfClass:NSDictionary.class] ? d : nil;
  NSString *b64 = [(*rest)[@"data"] isKindOfClass:NSString.class] ? (*rest)[@"data"] : nil;
  return b64 ? [[NSData alloc] initWithBase64EncodedString:b64 options:0] : nil;
}

// Decodes off the main thread (every page runs on it); while kDecodes frames decode, later ones replace each other: the
// newest wins.
- (void)submit:(NSData *)raw {
  if (decoding_ >= kDecodes) {
    pending_ = raw;
    return;
  }
  decoding_++;
  uint64_t gen = castGen_, n = ++submitted_;
  __weak PBHScreencast *weak = self;
  CGColorSpaceRef space = _pageColorSpace ? CGColorSpaceRetain(_pageColorSpace()) : NULL;
  CVPixelBufferRef last = frame_ ? CVPixelBufferRetain(frame_) : NULL;
  dispatch_async(queue_, ^{
    PBHScreencast *s = weak;
    if (!s) {
      CGColorSpaceRelease(space);
      CVPixelBufferRelease(last);
      return;
    }
    CFTimeInterval t0 = CACurrentMediaTime();
    NSDictionary *params = nil;
    NSData *picture = PictureOf(raw, &params);
    NSDictionary *meta = [params[@"metadata"] isKindOfClass:NSDictionary.class] ? params[@"metadata"] : nil;
    double stamp = [meta[@"timestamp"] isKindOfClass:NSNumber.class] ? [meta[@"timestamp"] doubleValue] : 0;
    int jw = 0, jh = 0;
    CVPixelBufferRef pb = picture.length ? [s decode:picture space:space width:&jw height:&jh] : NULL;
    BOOL same = pb && last && SamePixels(pb, last);
    CGColorSpaceRelease(space);
    double took = (CACurrentMediaTime() - t0) * 1000;
    double lag = stamp > 0 ? (NSDate.date.timeIntervalSince1970 - stamp) * 1000 : -1;
    NSUInteger bytes = picture.length;
    dispatch_async(dispatch_get_main_queue(), ^{
      s->decoding_--;
      // Only for the cast it was begun under.
      if (s->_casting && s->castGen_ == gen) {
        if (pb && n > s->delivered_) {
          s->delivered_ = n;
          s->jpegW_ = jw;
          s->jpegH_ = jh;
          // Compared with `last`: another frame shown meanwhile makes it a change.
          [s decoded:pb same:same && last == s->frame_ ms:took lag:lag bytes:bytes];
        } else if (!pb) {
          s->sec_.decodeErrors++;
          if (s->cur_) s->cur_->run.decodeErrors++;
        }
      }
      if (pb) CVPixelBufferRelease(pb);
      if (last) CVPixelBufferRelease(last);
      NSData *next = s->pending_;
      s->pending_ = nil;
      if (next && s->_casting) [s submit:next];
    });
  });
}

// Decode queue. A stream can only say sRGB or Display P3: the page's display pixels go out as they are under the nearer of
// the two (converting costs 12 ms or more per 4 Mpx frame), and are converted to P3 only on a display far from both.
- (void)useSpace:(CGColorSpaceRef)page {
  static CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB), p3 = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
  constexpr int kNear = 12;
  if (!page || CGColorSpaceGetModel(page) != kCGColorSpaceModelRGB) page = srgb;
  if (space_ && CFEqual(space_, page)) return;
  int asSrgb = WorstError(page, srgb), asP3 = WorstError(page, p3);
  p3_ = asP3 <= asSrgb || asSrgb > kNear;
  CGColorSpaceRef draw = std::min(asSrgb, asP3) <= kNear ? page : p3;
  CGColorSpaceRetain(page);
  CGColorSpaceRetain(draw);
  CGColorSpaceRelease(space_);
  CGColorSpaceRelease(drawSpace_);
  space_ = page;
  drawSpace_ = draw;
}

static CGImageRef ImageOf(NSData *picture) CF_RETURNS_RETAINED {
  CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)picture, NULL);
  if (!src) return NULL;
  CGImageRef img = CGImageSourceCreateImageAtIndex(
      src, 0, (__bridge CFDictionaryRef) @{(__bridge NSString *)kCGImageSourceShouldCacheImmediately : @YES});
  CFRelease(src);
  return img;
}

// Decode queue: the picture as a BGRA IOSurface-backed pixel buffer marked with its colours (useSpace:). An odd width
// or height is cropped to even (the right column / bottom row), so the encoder never has to resample for 4:2:0.
- (CVPixelBufferRef)decode:(NSData *)picture space:(CGColorSpaceRef)space width:(int *)jw height:(int *)jh CF_RETURNS_RETAINED {
  std::string_view data(static_cast<const char *>(picture.bytes), picture.length);
  CGImageRef img = NULL;
  std::optional<pbh::CastPng> png = pbh::CastPngInfo(data);
  if (png) {
    *jw = png->width;
    *jh = png->height;
  } else {
    if (!(img = ImageOf(picture))) return NULL;
    *jw = (int)CGImageGetWidth(img);
    *jh = (int)CGImageGetHeight(img);
  }
  int w = *jw & ~1, h = *jh & ~1;
  BOOL p3 = NO, asIs = NO;
  CGColorSpaceRef page = NULL, draw = NULL;
  CVPixelBufferRef pb = w >= 2 && h >= 2 ? [self bufferWidth:w height:h space:space page:&page draw:&draw p3:&p3] : NULL;
  if (!pb) {
    CGImageRelease(img);
    return NULL;
  }
  asIs = CFEqual(page, draw);
  CVPixelBufferLockBaseAddress(pb, 0);
  uint8_t *to = static_cast<uint8_t *>(CVPixelBufferGetBaseAddress(pb));
  size_t stride = CVPixelBufferGetBytesPerRow(pb);
  BOOL done = png && asIs && pbh::DecodeCastPng(data, w, h, to, stride);
  if (!done && !img) img = ImageOf(picture);
  if (!done && img) {
    // The picture has no profile and ImageIO calls it sRGB; the pixels are the display's.
    if (CGImageRef own = CGImageCreateCopyWithColorSpace(img, page)) {
      CGImageRelease(img);
      img = own;
    }
    CGContextRef ctx = CGBitmapContextCreate(to, (size_t)w, (size_t)h, 8, stride, draw,
                                             (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | (CGBitmapInfo)kCGBitmapByteOrder32Little);
    if (ctx) {
      CGContextSetBlendMode(ctx, kCGBlendModeCopy);
      // Top-left aligned (context origin is bottom-left): the extra bottom row and right column fall outside.
      CGContextDrawImage(ctx, CGRectMake(0, h - *jh, *jw, *jh), img);
      CGContextRelease(ctx);
      done = YES;
    }
  }
  CVPixelBufferUnlockBaseAddress(pb, 0);
  CGImageRelease(img);
  CGColorSpaceRelease(page);
  CGColorSpaceRelease(draw);
  if (!done) {
    CVPixelBufferRelease(pb);
    return NULL;
  }
  CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey,
                        p3 ? kCVImageBufferColorPrimaries_P3_D65 : kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
  CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, kCVAttachmentMode_ShouldPropagate);
  return pb;
}

// A buffer from the pool, and (retained) the colours `space` means.
- (CVPixelBufferRef)bufferWidth:(int)w height:(int)h space:(CGColorSpaceRef)space page:(CGColorSpaceRef *)page
                           draw:(CGColorSpaceRef *)draw p3:(BOOL *)p3 CF_RETURNS_RETAINED {
  @synchronized(self) {
    if (!pool_ || poolW_ != w || poolH_ != h) {
      if (pool_) CVPixelBufferPoolRelease(pool_);
      pool_ = NULL;
      NSDictionary *attrs = @{
        (__bridge NSString *)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA),
        (__bridge NSString *)kCVPixelBufferWidthKey : @(w),
        (__bridge NSString *)kCVPixelBufferHeightKey : @(h),
        (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey : @{}
      };
      CVPixelBufferPoolCreate(NULL, NULL, (__bridge CFDictionaryRef)attrs, &pool_);
      poolW_ = w;
      poolH_ = h;
    }
    CVPixelBufferRef pb = NULL;
    if (!pool_ || CVPixelBufferPoolCreatePixelBuffer(NULL, pool_, &pb) != kCVReturnSuccess) return NULL;
    [self useSpace:space];
    *page = CGColorSpaceRetain(space_);
    *draw = CGColorSpaceRetain(drawSpace_);
    *p3 = p3_;
    return pb;
  }
}

- (void)decoded:(CVPixelBufferRef)pb same:(BOOL)same ms:(double)ms lag:(double)lag bytes:(NSUInteger)bytes {
  frameW_ = (int)CVPixelBufferGetWidth(pb);
  frameH_ = (int)CVPixelBufferGetHeight(pb);
  for (Tally *t : {&sec_, cur_ ? &cur_->run : nullptr}) {
    if (!t) continue;
    t->decoded++;
    t->decodeMs += ms;
    t->jpegBytes += (double)bytes;
    if (lag >= 0) t->addLag(lag);
  }
  // The op's run counts every frame; media sessions already have this picture.
  if (same && !cur_) return;
  if (frame_) CVPixelBufferRelease(frame_);
  frame_ = CVPixelBufferRetain(pb);
  if (!same) {
    content_++;
    changedAt_ = CACurrentMediaTime();
    pacer_.Changed(changedAt_);
    passPacer_.Changed(changedAt_);
    [self scheduleStill];
  }
  [self frameReady];
}

// At most 60 encodes a second; a frame that comes too soon is encoded when its turn comes, so the last frame of a
// burst is never lost.
- (void)frameReady {
  dirty_ = YES;
  if (scheduled_) return;
  CFTimeInterval wait = lastEncode_ + 1.0 / 60 - CACurrentMediaTime();
  if (wait <= 0) {
    [self encode];
    return;
  }
  scheduled_ = YES;
  __weak PBHScreencast *weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    PBHScreencast *s = weak;
    if (!s) return;
    s->scheduled_ = NO;
    if (s->dirty_ && s->_casting) [s encode];
  });
}

// One decoded frame, every session's encoder (a held one only marks itself dirty).
- (void)encode {
  if (!frame_ || !_casting) return;
  dirty_ = NO;
  lastEncode_ = CACurrentMediaTime();
  for (PBHMediaSession *s in sessions_.allValues) {
    if (s.lastContent == content_ && !s.recoveryAsked) continue;  // a repeat, encoded for the op alone
    s.settling = NO;
    [s encode:frame_ content:content_];
    [self settle:s];
  }
  if (cur_) [cur_->session encode:frame_];
}

// The current second's share of an encoded frame (the run counts its own), then the frame to its consumer.
- (void)countEncoded:(NSData *)avcc info:(PBHFrameInfo)info {
  sec_.encoded++;
  sec_.encodeMs += (double)(info.encodedMicros - info.ptsMicros) / 1000.0;
  sec_.encodedBytes += (double)avcc.length;
  if (info.keyframe) sec_.keyframes++;
  if (self.onFrame) self.onFrame(avcc, info);
}

#pragma mark Stats

static NSDictionary *row(Tally &t, double secs, double cpu) {
  int d = std::max(t.decoded, 1), e = std::max(t.encoded, 1);
  secs = std::max(secs, 1e-3);
  return @{
    @"seconds" : @(round(secs * 100) / 100),
    @"captured_fps" : @(round(t.captured / secs * 10) / 10),
    @"decoded_fps" : @(round(t.decoded / secs * 10) / 10),
    @"decode_errors" : @(t.decodeErrors),
    @"delivered_fps" : @(round(t.encoded / secs * 10) / 10),
    @"jpeg_bytes_avg" : @(t.decoded ? (long)(t.jpegBytes / d) : 0),
    @"decode_ms_avg" : @(round(t.decodeMs / d * 100) / 100),
    @"f2pb_ms_p50" : @(round(pct(t.lagMs, 0.5) * 100) / 100),
    @"f2pb_ms_p99" : @(round(pct(t.lagMs, 0.99) * 100) / 100),
    @"encode_ms_avg" : @(round(t.encodeMs / e * 100) / 100),
    @"bitrate_kbps" : @(round(t.encodedBytes * 8 / secs / 1000)),
    @"cpu_pct_one_core" : @(round(cpu / secs * 1000) / 10),
    @"keyframes" : @(t.keyframes),
    @"frames_captured" : @(t.captured),
    @"frames_encoded" : @(t.encoded),
    @"encoded_bytes" : @((long)t.encodedBytes),
  };
}

- (NSDictionary *)stats {
  PBHCastRun *r = cur_;
  if (!_casting || !r) return @{};
  NSMutableDictionary *x = [row(r->run, CACurrentMediaTime() - r->run.since, cpuSeconds() - r->run.cpu0) mutableCopy];
  x[@"encoded_size"] = [NSString stringWithFormat:@"%dx%d", r->encW, r->encH];
  return x;
}

- (void)tick {
  if (!_casting) return;
  PBHCastRun *r = cur_;
  double secs = CACurrentMediaTime() - sec_.since;
  NSDictionary *x = row(sec_, secs, cpuSeconds() - sec_.cpu0);
  // Per-second diagnostics only while the `screencast` op runs (a viewer's cast would log every second for hours).
  if (r) PBHLogNS(@"cast %@ t=%d cap=%@ dec=%@ enc=%@ jpeg=%@B decode=%@ms f2pb p50=%@ p99=%@ms encode=%@ms kbps=%@ cpu=%@%% "
           @"frame=%dx%d enc=%dx%d key=%@",
           self.label, r ? r->ticks + 1 : 0, x[@"captured_fps"], x[@"decoded_fps"], x[@"delivered_fps"], x[@"jpeg_bytes_avg"],
           x[@"decode_ms_avg"], x[@"f2pb_ms_p50"], x[@"f2pb_ms_p99"], x[@"encode_ms_avg"], x[@"bitrate_kbps"],
           x[@"cpu_pct_one_core"], frameW_, frameH_, r ? r->encW : 0, r ? r->encH : 0, x[@"keyframes"]);
  if (sec_.decodeErrors) PBHLogNS(@"cast %@ %d frames failed to decode in the last second", self.label, sec_.decodeErrors);
  sec_.reset();
  // The first second (screencast and encoder start-up) is left out of the run's summary.
  if (r && ++r->ticks == 1) r->run.reset();
}

- (void)stop:(void (^)(NSDictionary *summary))done {
  PBHCastRun *r = cur_;
  if (!r) {
    if (done) done(@{});
    return;
  }
  // Everything the summary reads is taken now: a start handled before the block below runs starts a new run.
  cur_ = nil;
  opBox_ = {0, 0};
  double secs = CACurrentMediaTime() - r->run.since, cpu = cpuSeconds() - r->run.cpu0;
  NSString *frameSize = [NSString stringWithFormat:@"%dx%d", jpegW_, jpegH_];
  NSString *limit = [NSString stringWithFormat:@"%dx%d", r->maxW, r->maxH];
  int bitrate = self.bitrate;
  BOOL ltr = r->session.ltrEnabled;
  // Frames in flight come out first: their output is queued on main ahead of the block below (and lands in r, held by
  // the block).
  [r->session finish];
  [self updateCast:NO];  // the last user: the cast stops; else it goes on at the media sessions' box
  dispatch_async(dispatch_get_main_queue(), ^{
    NSMutableDictionary *sum = [row(r->run, secs, cpu) mutableCopy];
    sum[@"label"] = r.label;
    sum[@"frame_size"] = frameSize;
    sum[@"encoded_size"] = [NSString stringWithFormat:@"%dx%d", r->encW, r->encH];
    sum[@"limit"] = limit;
    sum[@"ltr"] = @(ltr);
    sum[@"bitrate_target_kbps"] = @(bitrate / 1000);
    PBHLogNS(@"cast %@ stopped: %@ fps captured, %@ delivered, f2pb p50 %@ ms, cpu %@%%, %@ kbps, %@ frames encoded, %@ "
             @"decode errors",
             r.label, sum[@"captured_fps"], sum[@"delivered_fps"], sum[@"f2pb_ms_p50"], sum[@"cpu_pct_one_core"],
             sum[@"bitrate_kbps"], sum[@"frames_encoded"], sum[@"decode_errors"]);
    if (done) done(sum);
  });
}

@end
