// A page's surface -> pixel buffers -> encoder sessions, with measurements (#322, #317, #325). See screencast.h.
#import "screencast.h"

#import <CoreVideo/CoreVideo.h>
#import <QuartzCore/QuartzCore.h>
#import <VideoToolbox/VideoToolbox.h>
#include <sys/resource.h>

#include <algorithm>
#include <atomic>
#include <cmath>

#include "args.h"
#include "media_channel.h"

static double cpuSeconds() {
  struct rusage r;
  getrusage(RUSAGE_SELF, &r);
  return (double)r.ru_utime.tv_sec + r.ru_utime.tv_usec / 1e6 + (double)r.ru_stime.tv_sec + r.ru_stime.tv_usec / 1e6;
}

// What one interval (a second, or the whole run) counted.
struct Tally {
  int captured = 0, copied = 0, encoded = 0, keyframes = 0;
  double copyMs = 0, encodeMs = 0, encodedBytes = 0;
  double since = 0, cpu0 = 0;
  void reset() {
    *this = Tally();
    since = CACurrentMediaTime();
    cpu0 = cpuSeconds();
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
  dispatch_queue_t queue_;  // stills
  CVPixelBufferPoolRef pool_;
  int poolW_, poolH_;
  VTPixelTransferSessionRef transfer_;  // a surface that isn't BGRA
  CGColorSpaceRef space_, drawSpace_;  // the page's, and the one frames are drawn in (equal = pixels copied as they are)
  BOOL p3_;                            // drawSpace_ is said to be Display P3 in the stream, else sRGB
  CVPixelBufferRef frame_;
  CFTimeInterval lastEncode_;
  BOOL dirty_, scheduled_;
  NSTimer *ticker_;
  Tally sec_;
  PBHCastRun *cur_;  // the op's run, nil when it is not running
  NSMutableDictionary<NSString *, PBHMediaSession *> *sessions_;
  int seenW_, seenH_;  // the surface's last size, since seenAt_
  CFTimeInterval seenAt_;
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

// `pb` (BGRA) shows what is in w x h pixels at `from` already.
static BOOL SamePixels(CVPixelBufferRef pb, const uint8_t *from, size_t stride, int w, int h) {
  if (CVPixelBufferGetWidth(pb) != (size_t)w || CVPixelBufferGetHeight(pb) != (size_t)h) return NO;
  CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
  const uint8_t *at = static_cast<const uint8_t *>(CVPixelBufferGetBaseAddress(pb));
  size_t row = CVPixelBufferGetBytesPerRow(pb);
  BOOL same = YES;
  for (int y = 0; same && y < h; y++) same = memcmp(at + (size_t)y * row, from + (size_t)y * stride, (size_t)w * 4) == 0;
  CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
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
                                   dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    _bitrate = 4000000;
    _label = @"cast";
    _resizeDelay = 0.15;
    _settleDelay = pbh::kSettleDelay;
    sessions_ = [NSMutableDictionary dictionary];
  }
  return self;
}

- (void)dealloc {
  gLiveCasts--;
  if (frame_) CVPixelBufferRelease(frame_);
  if (pool_) CVPixelBufferPoolRelease(pool_);
  if (transfer_) {
    VTPixelTransferSessionInvalidate(transfer_);
    CFRelease(transfer_);
  }
  CGColorSpaceRelease(space_);
  CGColorSpaceRelease(drawSpace_);
  for (PBHMediaSession *s in sessions_.allValues) [s invalidate];
  if (cur_) [cur_->session invalidate];
}

// Starts with the first session (or the op's run), stops with the last.
- (void)updateCast {
  BOOL wanted = cur_ || sessions_.count > 0;
  if (wanted == _casting) return;
  _casting = wanted;
  castGen_++;
  if (wanted) {
    sec_.reset();
    __weak PBHScreencast *weak = self;
    ticker_ = [NSTimer scheduledTimerWithTimeInterval:1.0
                                              repeats:YES
                                                block:^(NSTimer *) {
                                                  [weak tick];
                                                }];
    [self frameReady];  // what the page shows now: a still page draws no new frame
    return;
  }
  [ticker_ invalidate];
  ticker_ = nil;
  // Nothing of this cast may reach the next one: the frame waiting for its encode slot goes.
  dirty_ = NO;
  if (frame_) CVPixelBufferRelease(frame_);
  frame_ = NULL;
  PBHLogNS(@"cast %@ stopped (no session left)", self.label);
}

#pragma mark The op's run

- (void)startWithMaxW:(int)maxW maxH:(int)maxH {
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
  cur_->maxW = std::max(1, maxW);
  cur_->maxH = std::max(1, maxH);
  [self sizeRun];
  BOOL was = _casting;
  [self updateCast];
  if (fresh && was && frame_) [cur_->session encode:frame_];
}

// The op's box as its session's pixels: the page fitted inside, never scaled up.
- (void)sizeRun {
  if (!cur_ || !frame_) return;
  double w = (double)CVPixelBufferGetWidth(frame_), h = (double)CVPixelBufferGetHeight(frame_);
  double k = std::min({1.0, cur_->maxW / w, cur_->maxH / h});
  int area = std::max(4, (int)(w * k * h * k));
  if (cur_->session.maxPixels != area) cur_->session.maxPixels = area;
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

- (void)addSession:(PBHMediaSession *)session {
  if (!session.sid) return;
  PBHMediaSession *old = sessions_[session.sid];
  if (old && old != session) [old invalidate];
  sessions_[session.sid] = session;
  BOOL was = _casting;
  [self updateCast];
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
  [self updateCast];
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
  [self updateCast];
}

#pragma mark Frames

- (void)surfaceChanged {
  if (!_casting) return;
  sec_.captured++;
  if (cur_) cur_->run.captured++;
  [self frameReady];
}

// At most 60 a second; the last frame of a burst is read when its turn comes, so it is never lost.
- (void)frameReady {
  dirty_ = YES;
  [self scheduleIn:lastEncode_ + 1.0 / 60 - CACurrentMediaTime()];
}

- (void)scheduleIn:(double)wait {
  if (scheduled_) return;
  if (wait <= 0) return [self takeFrame];
  scheduled_ = YES;
  __weak PBHScreencast *weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    PBHScreencast *s = weak;
    if (!s) return;
    s->scheduled_ = NO;
    if (s->dirty_ && s->_casting) [s takeFrame];
  });
}

// Read at once, on the main thread: Chromium draws into the surface again two frames later, whoever still holds it.
- (void)takeFrame {
  IOSurfaceRef surface = _surface ? _surface() : NULL;
  if (!surface) return;  // no page yet: its first frame comes here
  CFTimeInterval now = CACurrentMediaTime();
  int w = (int)IOSurfaceGetWidth(surface) & ~1, h = (int)IOSurfaceGetHeight(surface) & ~1;
  if (w < 2 || h < 2) return;
  if (w != seenW_ || h != seenH_) {
    seenW_ = w;
    seenH_ = h;
    seenAt_ = now;
  }
  // Every size starts the encoders over: a page being resized is read once it keeps one.
  if (frame_ && (CVPixelBufferGetWidth(frame_) != (size_t)w || CVPixelBufferGetHeight(frame_) != (size_t)h) &&
      seenAt_ + _resizeDelay - now > 0.001)
    return [self scheduleIn:seenAt_ + _resizeDelay - now];
  dirty_ = NO;
  // Slots 1/60 s apart, however late this one ran.
  lastEncode_ = now - lastEncode_ < 2.0 / 60 ? lastEncode_ + 1.0 / 60 : now;
  BOOL same = NO;
  CVPixelBufferRef pb = [self copy:surface width:w height:h same:&same];
  if (!pb) return PBHLogNS(@"cast %@ can't read a %dx%d surface", self.label, w, h);
  double ms = (CACurrentMediaTime() - now) * 1000;
  for (Tally *t : {&sec_, cur_ ? &cur_->run : nullptr}) {
    if (!t) continue;
    t->copied++;
    t->copyMs += ms;
  }
  if (!same) {
    if (frame_) CVPixelBufferRelease(frame_);
    frame_ = CVPixelBufferRetain(pb);
    content_++;
    changedAt_ = CACurrentMediaTime();
    pacer_.Changed(changedAt_);
    passPacer_.Changed(changedAt_);
    [self sizeRun];
    [self scheduleStill];
  }
  CVPixelBufferRelease(pb);
  [self encode];
}

// YES = the colours changed. A stream can only say sRGB or Display P3: the page's display pixels go out as they are under the nearer of
// the two (converting costs 12 ms or more per 4 Mpx frame), and are converted to P3 only on a display far from both.
- (BOOL)useSpace:(CGColorSpaceRef)page {
  static CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB), p3 = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
  constexpr int kNear = 12;
  if (!page || CGColorSpaceGetModel(page) != kCGColorSpaceModelRGB) page = srgb;
  if (space_ && CFEqual(space_, page)) return NO;
  int asSrgb = WorstError(page, srgb), asP3 = WorstError(page, p3);
  p3_ = asP3 <= asSrgb || asSrgb > kNear;
  CGColorSpaceRef draw = std::min(asSrgb, asP3) <= kNear ? page : p3;
  CGColorSpaceRetain(page);
  CGColorSpaceRetain(draw);
  CGColorSpaceRelease(space_);
  CGColorSpaceRelease(drawSpace_);
  space_ = page;
  drawSpace_ = draw;
  return YES;
}

// The surface as a BGRA pixel buffer marked with its colours (useSpace:), or the last frame (`same`) when it shows that. w, h
// are even (the right column / bottom row is left out), so the encoder never has to resample for 4:2:0.
- (CVPixelBufferRef)copy:(IOSurfaceRef)surface width:(int)w height:(int)h same:(BOOL *)same CF_RETURNS_RETAINED {
  if (IOSurfaceGetPixelFormat(surface) != kCVPixelFormatType_32BGRA) {
    CVPixelBufferRef bgra = [self bgraOf:surface];
    IOSurfaceRef own = bgra ? CVPixelBufferGetIOSurface(bgra) : NULL;
    CVPixelBufferRef pb = own ? [self copy:own width:w height:h same:same] : NULL;
    CVPixelBufferRelease(bgra);
    return pb;
  }
  BOOL recoloured = [self useSpace:_pageColorSpace ? _pageColorSpace() : NULL];
  BOOL asIs = CFEqual(space_, drawSpace_);
  if (IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL) != kIOReturnSuccess) return NULL;
  const uint8_t *from = static_cast<const uint8_t *>(IOSurfaceGetBaseAddress(surface));
  size_t stride = IOSurfaceGetBytesPerRow(surface);
  CVPixelBufferRef pb = NULL;
  if (frame_ && asIs && !recoloured && SamePixels(frame_, from, stride, w, h)) {
    *same = YES;
    pb = CVPixelBufferRetain(frame_);
  } else if ((pb = [self bufferWidth:w height:h])) {
    CVPixelBufferLockBaseAddress(pb, 0);
    uint8_t *to = static_cast<uint8_t *>(CVPixelBufferGetBaseAddress(pb));
    size_t row = CVPixelBufferGetBytesPerRow(pb);
    if (asIs) {
      for (int y = 0; y < h; y++) memcpy(to + (size_t)y * row, from + (size_t)y * stride, (size_t)w * 4);
    } else {
      [self draw:from stride:stride into:to stride:row width:w height:h];
      *same = frame_ && !recoloured && SamePixels(frame_, to, row, w, h);
    }
    CVPixelBufferUnlockBaseAddress(pb, 0);
    CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey,
                          p3_ ? kCVImageBufferColorPrimaries_P3_D65 : kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, kCVAttachmentMode_ShouldPropagate);
  }
  IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
  return pb;
}

- (CVPixelBufferRef)bgraOf:(IOSurfaceRef)surface CF_RETURNS_RETAINED {
  CVPixelBufferRef in = NULL, out = NULL;
  NSDictionary *attrs = @{(__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey : @{}};
  if (!transfer_) VTPixelTransferSessionCreate(NULL, &transfer_);
  if (transfer_ && CVPixelBufferCreateWithIOSurface(NULL, surface, NULL, &in) == kCVReturnSuccess &&
      CVPixelBufferCreate(NULL, IOSurfaceGetWidth(surface), IOSurfaceGetHeight(surface), kCVPixelFormatType_32BGRA,
                          (__bridge CFDictionaryRef)attrs, &out) == kCVReturnSuccess &&
      VTPixelTransferSessionTransferImage(transfer_, in, out) != noErr) {
    CVPixelBufferRelease(out);
    out = NULL;
  }
  CVPixelBufferRelease(in);
  return out;
}

// The page's pixels in drawSpace_'s colours.
- (void)draw:(const uint8_t *)from stride:(size_t)stride into:(uint8_t *)to stride:(size_t)row width:(int)w height:(int)h {
  constexpr CGBitmapInfo info = (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | (CGBitmapInfo)kCGBitmapByteOrder32Little;
  CGDataProviderRef data = CGDataProviderCreateWithData(NULL, from, stride * (size_t)h, NULL);
  CGImageRef img = CGImageCreate((size_t)w, (size_t)h, 8, 32, stride, space_, info, data, NULL, false, kCGRenderingIntentDefault);
  CGContextRef ctx = CGBitmapContextCreate(to, (size_t)w, (size_t)h, 8, row, drawSpace_, info);
  if (img && ctx) CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), img);
  CGContextRelease(ctx);
  CGImageRelease(img);
  CGDataProviderRelease(data);
}

- (CVPixelBufferRef)bufferWidth:(int)w height:(int)h CF_RETURNS_RETAINED {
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
  if (pool_) CVPixelBufferPoolCreatePixelBuffer(NULL, pool_, &pb);
  return pb;
}

// The latest frame to every session's encoder (a held one only marks itself dirty).
- (void)encode {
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

- (NSString *)frameSize {
  return frame_ ? [NSString stringWithFormat:@"%zux%zu", CVPixelBufferGetWidth(frame_), CVPixelBufferGetHeight(frame_)] : @"0x0";
}

static NSDictionary *row(Tally &t, double secs, double cpu) {
  int c = std::max(t.copied, 1), e = std::max(t.encoded, 1);
  secs = std::max(secs, 1e-3);
  return @{
    @"seconds" : @(round(secs * 100) / 100),
    @"captured_fps" : @(round(t.captured / secs * 10) / 10),
    @"delivered_fps" : @(round(t.encoded / secs * 10) / 10),
    @"copy_ms_avg" : @(round(t.copyMs / c * 100) / 100),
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
  if (r) PBHLogNS(@"cast %@ t=%d cap=%@ enc=%@ copy=%@ms encode=%@ms kbps=%@ cpu=%@%% frame=%@ enc=%dx%d key=%@", self.label, r->ticks + 1,
           x[@"captured_fps"], x[@"delivered_fps"], x[@"copy_ms_avg"], x[@"encode_ms_avg"], x[@"bitrate_kbps"], x[@"cpu_pct_one_core"],
           [self frameSize], r->encW, r->encH, x[@"keyframes"]);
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
  double secs = CACurrentMediaTime() - r->run.since, cpu = cpuSeconds() - r->run.cpu0;
  NSString *frameSize = [self frameSize];
  NSString *limit = [NSString stringWithFormat:@"%dx%d", r->maxW, r->maxH];
  int bitrate = self.bitrate;
  BOOL ltr = r->session.ltrEnabled;
  // Frames in flight come out first: their output is queued on main ahead of the block below (and lands in r, held by
  // the block).
  [r->session finish];
  [self updateCast];
  dispatch_async(dispatch_get_main_queue(), ^{
    NSMutableDictionary *sum = [row(r->run, secs, cpu) mutableCopy];
    sum[@"label"] = r.label;
    sum[@"frame_size"] = frameSize;
    sum[@"encoded_size"] = [NSString stringWithFormat:@"%dx%d", r->encW, r->encH];
    sum[@"limit"] = limit;
    sum[@"ltr"] = @(ltr);
    sum[@"bitrate_target_kbps"] = @(bitrate / 1000);
    PBHLogNS(@"cast %@ stopped: %@ fps captured, %@ delivered, cpu %@%%, %@ kbps, %@ frames encoded", r.label, sum[@"captured_fps"],
             sum[@"delivered_fps"], sum[@"cpu_pct_one_core"], sum[@"bitrate_kbps"], sum[@"frames_encoded"]);
    if (done) done(sum);
  });
}

@end
