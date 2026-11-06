// Screencast → pixel buffers → H.264, with measurements (#315, Task 6).
// See cast.h.
#import "cast.h"

#import <CoreVideo/CoreVideo.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#include <stdlib.h>
#include <sys/resource.h>

#include <algorithm>
#include <vector>

#import "encoder.h"

static double cpuSeconds() {
  struct rusage r;
  getrusage(RUSAGE_SELF, &r);
  return r.ru_utime.tv_sec + r.ru_utime.tv_usec / 1e6 + r.ru_stime.tv_sec + r.ru_stime.tv_usec / 1e6;
}

static double pct(std::vector<double> v, double p) {
  if (v.empty()) return 0;
  std::sort(v.begin(), v.end());
  size_t i = (size_t)std::min<double>(v.size() - 1, std::max(0.0, std::ceil(p * v.size()) - 1));
  return v[i];
}

// The screencast's session id, found without parsing the message (which
// carries the whole JPEG as base64): Chromium writes it last, so only the
// last 256 bytes are scanned.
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

// Latency samples kept per interval: a uniform reservoir, so a long cast's
// percentiles stay representative in bounded memory.
static const size_t kLagSamples = 4096;
// Per-second rows kept for the summary (the oldest are dropped).
static const NSUInteger kSecondsKept = 600;

// What one interval (a second, or the whole run) counted.
struct Tally {
  int captured = 0, decoded = 0, encoded = 0, keyframes = 0, decodeErrors = 0;
  double jpegBytes = 0, decodeMs = 0, encodeMs = 0, encodedBytes = 0;
  std::vector<double> lagMs;  // screencast frame timestamp → pixel buffer ready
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

// One cast, start to stop: its encoder, output file and run totals. Frames
// still in flight when it stops land here, never in the next cast (stop's
// summary holds this object until they are out).
@interface PCEFCastRun : NSObject {
 @public
  FILE *out;
  PCEFEncoder *encoder;
  Tally run;
  int written, writtenKeys, encW, encH;
  NSUInteger secondsDropped;
}
@property(nonatomic, copy) NSString *label, *outPath, *summaryPath;
@property(nonatomic, strong) NSMutableArray<NSDictionary *> *seconds;
@end

@implementation PCEFCastRun
- (void)dealloc {
  if (out) fclose(out);
}

// Main queue (the encoder hops there).
- (void)encoded:(NSData *)avcc info:(PCEFFrameInfo)info {
  run.encoded++;
  run.encodeMs += (info.encodedMicros - info.ptsMicros) / 1000.0;
  run.encodedBytes += avcc.length;
  if (info.keyframe) run.keyframes++;
  encW = info.width;
  encH = info.height;
  if (!out) return;
  // Annex B: every 4-byte NAL length becomes a start code (same size).
  NSMutableData *annexB = [avcc mutableCopy];
  uint8_t *p = (uint8_t *)annexB.mutableBytes;
  size_t n = annexB.length, i = 0;
  while (i + 4 <= n) {
    uint32_t len = ((uint32_t)p[i] << 24) | ((uint32_t)p[i + 1] << 16) | ((uint32_t)p[i + 2] << 8) | p[i + 3];
    p[i] = p[i + 1] = p[i + 2] = 0;
    p[i + 3] = 1;
    i += 4 + len;
  }
  fwrite(annexB.bytes, 1, annexB.length, out);
  written++;
  if (info.keyframe) writtenKeys++;
}
@end

@implementation PCEFScreencast {
  PCEFDevTools *dt_;
  dispatch_queue_t queue_;
  // Decode queue only.
  CVPixelBufferPoolRef pool_;
  int poolW_, poolH_;
  // Main thread.
  NSSize px_;
  int maxW_, maxH_;
  CFTimeInterval lastAck_;
  BOOL decoding_;
  NSData *pending_;
  CVPixelBufferRef frame_;
  CFTimeInterval lastEncode_;
  BOOL dirty_, scheduled_;
  NSTimer *ticker_;
  int ticks_;
  Tally sec_;
  PCEFCastRun *cur_;  // nil when not casting
  int jpegW_, jpegH_, frameW_, frameH_;
  uint64_t restartGen_;
  // Bumped on every start and stop: a decode begun under another cast is
  // dropped.
  uint64_t castGen_;
}

- (instancetype)initWithDevTools:(PCEFDevTools *)devtools {
  if ((self = [super init])) {
    dt_ = devtools;
    queue_ = dispatch_queue_create("dev.percolator.cef-spike.screencast", DISPATCH_QUEUE_SERIAL);
    _bitrate = 4000000;
    _label = @"cast";
  }
  return self;
}

- (void)dealloc {
  if (frame_) CVPixelBufferRelease(frame_);
  if (pool_) CVPixelBufferPoolRelease(pool_);
  if (cur_) [cur_->encoder invalidate];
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
    // No page size yet: the budget itself. Never 0, which Chromium reads
    // as "unconstrained".
    hlog(@"cast %@ page size %.0fx%.0f unknown, using the limit", self.label, w, h);
  }
  mw = std::clamp(mw, 1, 4096);
  mh = std::clamp(mh, 1, 4096);
  hlog(@"cast %@ start page %.0fx%.0f px, limit %dx%d → maxWidth %d maxHeight %d", self.label, w, h, maxW_, maxH_, mw, mh);
  [dt_ send:@"Page.startScreencast"
      params:@{@"format" : @"jpeg", @"quality" : @85, @"maxWidth" : @(mw), @"maxHeight" : @(mh), @"everyNthFrame" : @1}];
}

- (void)startWithPixels:(NSSize)px maxW:(int)maxW maxH:(int)maxH {
  px_ = px;
  maxW_ = std::max(1, maxW);
  maxH_ = std::max(1, maxH);
  if (_casting) {
    [dt_ send:@"Page.stopScreencast" params:nil];
    [self sendStart];
    return;
  }
  _casting = YES;
  castGen_++;
  PCEFCastRun *r = [PCEFCastRun new];
  r.label = self.label;
  r.outPath = self.outPath;
  r.summaryPath = self.summaryPath;
  r.seconds = [NSMutableArray array];
  if (r.outPath.length) {
    r->out = fopen(r.outPath.fileSystemRepresentation, "wb");
    if (!r->out) hlog(@"cast: cannot write %@", r.outPath);
  }
  // Weak both ways: a screencast or run dropped without a stop is freed
  // (the encoder holds this block).
  __weak PCEFScreencast *weak = self;
  __weak PCEFCastRun *wr = r;
  r->encoder = [[PCEFEncoder alloc] initWithBitrate:self.bitrate
                                                fps:60
                                          maxPixels:0
                                             output:^(NSData *avcc, PCEFFrameInfo info) {
                                               PCEFCastRun *run = wr;
                                               if (!run) return;
                                               [run encoded:avcc info:info];
                                               PCEFScreencast *s = weak;
                                               if (s && s->cur_ == run) [s countEncoded:avcc info:info];
                                             }];
  cur_ = r;
  ticks_ = 0;
  sec_.reset();
  r->run.reset();
  ticker_ = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *) { [weak tick]; }];
  [self sendStart];
}

- (void)resize:(NSSize)px {
  if (!_casting || NSEqualSizes(px, px_)) return;
  px_ = px;
  uint64_t gen = ++restartGen_;
  __weak PCEFScreencast *weak = self;
  // Debounced: a live resize sends many sizes.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    PCEFScreencast *s = weak;
    if (!s || !s->_casting || s->restartGen_ != gen) return;
    [s startWithPixels:s->px_ maxW:s->maxW_ maxH:s->maxH_];
  });
}

- (void)requestKeyframe {
  if (!cur_) return;
  [cur_->encoder requestKeyframe];
  hlog(@"cast %@ keyframe requested", self.label);
}

#pragma mark Frames

// Each ack gets its own 1/60 s slot: Chromium captures (and JPEG-encodes)
// the next frame only after an ack and keeps more than one in flight, so
// this caps its work at 60 a second on a 120 Hz display.
- (void)ack:(NSNumber *)sid {
  CFTimeInterval now = CACurrentMediaTime(), at = std::max(now, lastAck_ + 1.0 / 60);
  lastAck_ = at;
  PCEFDevTools *dt = dt_;
  // Never sent from here, even when due now: this runs inside CEF's
  // DevTools observer callback, and sending from it re-enters Chromium's
  // observer list (logged as an observer_list.h reentrancy check failure).
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(std::max(0.0, at - now) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    // Even if the screencast stopped since: Chromium counts unacked frames
    // across a stop, and a restarted screencast would wait on them.
    [dt send:@"Page.screencastFrameAck" params:@{@"sessionId" : sid}];
  });
}

- (void)frame:(NSData *)raw {
  if (NSNumber *sid = sessionIdOf(raw)) [self ack:sid];
  if (!_casting) return;
  sec_.captured++;
  cur_->run.captured++;
  [self submit:raw];
}

// Decodes off the main thread (every page runs on it); while one frame
// decodes, later ones replace each other: the newest wins.
- (void)submit:(NSData *)raw {
  if (decoding_) {
    pending_ = raw;
    return;
  }
  decoding_ = YES;
  uint64_t gen = castGen_;
  __weak PCEFScreencast *weak = self;
  dispatch_async(queue_, ^{
    PCEFScreencast *s = weak;
    if (!s) return;
    NSDictionary *params = [NSJSONSerialization JSONObjectWithData:raw options:0 error:nil];
    if (![params isKindOfClass:NSDictionary.class]) params = nil;
    NSString *b64 = [params[@"data"] isKindOfClass:NSString.class] ? params[@"data"] : nil;
    NSData *jpeg = b64 ? [[NSData alloc] initWithBase64EncodedString:b64 options:0] : nil;
    NSDictionary *meta = [params[@"metadata"] isKindOfClass:NSDictionary.class] ? params[@"metadata"] : nil;
    double stamp = [meta[@"timestamp"] isKindOfClass:NSNumber.class] ? [meta[@"timestamp"] doubleValue] : 0;
    CFTimeInterval t0 = CACurrentMediaTime();
    int jw = 0, jh = 0;
    CVPixelBufferRef pb = jpeg.length ? [s decode:jpeg width:&jw height:&jh] : NULL;
    double took = (CACurrentMediaTime() - t0) * 1000;
    double lag = stamp > 0 ? (NSDate.date.timeIntervalSince1970 - stamp) * 1000 : -1;
    NSUInteger bytes = jpeg.length;
    dispatch_async(dispatch_get_main_queue(), ^{
      s->decoding_ = NO;
      // Only for the cast it was begun under.
      if (s->_casting && s->castGen_ == gen) {
        if (pb) {
          s->jpegW_ = jw;
          s->jpegH_ = jh;
          [s decoded:pb ms:took lag:lag bytes:bytes];
        } else {
          s->sec_.decodeErrors++;
          s->cur_->run.decodeErrors++;
        }
      }
      if (pb) CVPixelBufferRelease(pb);
      NSData *next = s->pending_;
      s->pending_ = nil;
      if (next && s->_casting) [s submit:next];
    });
  });
}

// Decode queue: the JPEG as a BGRA IOSurface-backed pixel buffer. An odd
// width or height is cropped to even (the right column / bottom row), so the
// encoder never has to resample for 4:2:0.
- (CVPixelBufferRef)decode:(NSData *)jpeg width:(int *)jw height:(int *)jh CF_RETURNS_RETAINED {
  CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)jpeg, NULL);
  if (!src) return NULL;
  CGImageRef img = CGImageSourceCreateImageAtIndex(
      src, 0, (__bridge CFDictionaryRef) @{(__bridge NSString *)kCGImageSourceShouldCacheImmediately : @YES});
  CFRelease(src);
  if (!img) return NULL;
  int iw = (int)CGImageGetWidth(img), ih = (int)CGImageGetHeight(img);
  int w = iw & ~1, h = ih & ~1;
  *jw = iw;
  *jh = ih;
  if (w < 2 || h < 2) {
    CGImageRelease(img);
    return NULL;
  }
  if (!pool_ || poolW_ != w || poolH_ != h) {
    if (pool_) CVPixelBufferPoolRelease(pool_);
    pool_ = NULL;
    NSDictionary *attrs = @{(__bridge NSString *)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA),
                            (__bridge NSString *)kCVPixelBufferWidthKey : @(w),
                            (__bridge NSString *)kCVPixelBufferHeightKey : @(h),
                            (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey : @{}};
    CVPixelBufferPoolCreate(NULL, NULL, (__bridge CFDictionaryRef)attrs, &pool_);
    poolW_ = w;
    poolH_ = h;
  }
  CVPixelBufferRef pb = NULL;
  if (!pool_ || CVPixelBufferPoolCreatePixelBuffer(NULL, pool_, &pb) != kCVReturnSuccess) {
    CGImageRelease(img);
    return NULL;
  }
  CVPixelBufferLockBaseAddress(pb, 0);
  static CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(pb), w, h, 8, CVPixelBufferGetBytesPerRow(pb), cs,
                                           (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | (CGBitmapInfo)kCGBitmapByteOrder32Little);
  if (ctx) {
    CGContextSetBlendMode(ctx, kCGBlendModeCopy);
    // Top-left aligned (context origin is bottom-left): the extra bottom
    // row and right column fall outside.
    CGContextDrawImage(ctx, CGRectMake(0, h - ih, iw, ih), img);
    CGContextRelease(ctx);
  }
  CVPixelBufferUnlockBaseAddress(pb, 0);
  CGImageRelease(img);
  if (!ctx) {
    CVPixelBufferRelease(pb);
    return NULL;
  }
  return pb;
}

- (void)decoded:(CVPixelBufferRef)pb ms:(double)ms lag:(double)lag bytes:(NSUInteger)bytes {
  if (frame_) CVPixelBufferRelease(frame_);
  frame_ = CVPixelBufferRetain(pb);
  frameW_ = (int)CVPixelBufferGetWidth(pb);
  frameH_ = (int)CVPixelBufferGetHeight(pb);
  for (Tally *t : {&sec_, &cur_->run}) {
    t->decoded++;
    t->decodeMs += ms;
    t->jpegBytes += bytes;
    if (lag >= 0) t->addLag(lag);
  }
  [self frameReady];
}

// At most 60 encodes a second; a frame that comes too soon is encoded when
// its turn comes, so the last frame of a burst is never lost.
- (void)frameReady {
  dirty_ = YES;
  if (scheduled_) return;
  CFTimeInterval wait = lastEncode_ + 1.0 / 60 - CACurrentMediaTime();
  if (wait <= 0) {
    [self encode];
    return;
  }
  scheduled_ = YES;
  __weak PCEFScreencast *weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    PCEFScreencast *s = weak;
    if (!s) return;
    s->scheduled_ = NO;
    if (s->dirty_ && s->_casting) [s encode];
  });
}

- (void)encode {
  if (!frame_ || !cur_) return;
  dirty_ = NO;
  lastEncode_ = CACurrentMediaTime();
  [cur_->encoder encodePixelBuffer:frame_];
}

// The current second's share of an encoded frame (the run counts its own).
- (void)countEncoded:(NSData *)avcc info:(PCEFFrameInfo)info {
  sec_.encoded++;
  sec_.encodeMs += (info.encodedMicros - info.ptsMicros) / 1000.0;
  sec_.encodedBytes += avcc.length;
  if (info.keyframe) sec_.keyframes++;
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
    @"f2pb_samples" : @(t.lagSeen),
    @"encode_ms_avg" : @(round(t.encodeMs / e * 100) / 100),
    @"bitrate_kbps" : @(round(t.encodedBytes * 8 / secs / 1000)),
    @"cpu_pct_one_core" : @(round(cpu / secs * 1000) / 10),
    @"keyframes" : @(t.keyframes),
    @"frames_captured" : @(t.captured),
    @"frames_encoded" : @(t.encoded),
    @"encoded_bytes" : @((long)t.encodedBytes),
  };
}

- (void)tick {
  PCEFCastRun *r = cur_;
  if (!_casting || !r) return;
  double secs = CACurrentMediaTime() - sec_.since;
  NSDictionary *x = row(sec_, secs, cpuSeconds() - sec_.cpu0);
  hlog(@"cast %@ t=%d cap=%@ dec=%@ enc=%@ jpeg=%@B decode=%@ms f2pb p50=%@ p99=%@ms encode=%@ms kbps=%@ cpu=%@%% frame=%dx%d "
       @"enc=%dx%d key=%@",
       r.label, ticks_ + 1, x[@"captured_fps"], x[@"decoded_fps"], x[@"delivered_fps"], x[@"jpeg_bytes_avg"],
       x[@"decode_ms_avg"], x[@"f2pb_ms_p50"], x[@"f2pb_ms_p99"], x[@"encode_ms_avg"], x[@"bitrate_kbps"],
       x[@"cpu_pct_one_core"], frameW_, frameH_, r->encW, r->encH, x[@"keyframes"]);
  // At most one line a second, only when a frame failed.
  if (sec_.decodeErrors) hlog(@"cast %@ %d frames failed to decode in the last second", r.label, sec_.decodeErrors);
  if (r.seconds.count >= kSecondsKept) {
    [r.seconds removeObjectAtIndex:0];
    r->secondsDropped++;
  }
  [r.seconds addObject:x];
  sec_.reset();
  // The first second (screencast and encoder start-up) is left out of the
  // run's summary.
  if (++ticks_ == 1) r->run.reset();
}

- (void)stop {
  if (!_casting) return;
  _casting = NO;
  castGen_++;
  restartGen_++;
  [ticker_ invalidate];
  ticker_ = nil;
  [dt_ send:@"Page.stopScreencast" params:nil];
  // Nothing of this cast may reach the next one: a decode in flight is
  // dropped by castGen_, and the frame waiting for its encode slot goes.
  dirty_ = NO;
  pending_ = nil;
  if (frame_) CVPixelBufferRelease(frame_);
  frame_ = NULL;
  // Everything the summary reads is taken now: a `cast on` handled before
  // the block below runs starts a new run with its own encoder and file.
  PCEFCastRun *r = cur_;
  cur_ = nil;
  double secs = CACurrentMediaTime() - r->run.since, cpu = cpuSeconds() - r->run.cpu0;
  NSString *frameSize = [NSString stringWithFormat:@"%dx%d", jpegW_, jpegH_];
  NSString *bufferSize = [NSString stringWithFormat:@"%dx%d", frameW_, frameH_];
  NSString *limit = [NSString stringWithFormat:@"%dx%d", maxW_, maxH_];
  NSString *page = [NSString stringWithFormat:@"%.0fx%.0f", px_.width, px_.height];
  int bitrate = self.bitrate;
  // Frames in flight come out first: their output is queued on main ahead
  // of the block below (and lands in r, held by the block).
  [r->encoder invalidate];
  dispatch_async(dispatch_get_main_queue(), ^{
    NSMutableDictionary *sum = [row(r->run, secs, cpu) mutableCopy];
    sum[@"label"] = r.label;
    sum[@"frame_size"] = frameSize;
    sum[@"buffer_size"] = bufferSize;
    sum[@"encoded_size"] = [NSString stringWithFormat:@"%dx%d", r->encW, r->encH];
    sum[@"limit"] = limit;
    sum[@"page_pixels"] = page;
    sum[@"ltr"] = @(r->encoder.ltrEnabled);
    sum[@"bitrate_target_kbps"] = @(bitrate / 1000);
    sum[@"per_second"] = r.seconds ?: @[];
    sum[@"per_second_dropped"] = @(r->secondsDropped);
    if (r->out) {
      fclose(r->out);
      r->out = NULL;
      sum[@"stream"] = r.outPath;
      sum[@"stream_frames"] = @(r->written);
      sum[@"stream_keyframes"] = @(r->writtenKeys);
    }
    r->encoder = nil;
    hlog(@"cast %@ stopped: %@ fps captured, %@ delivered, f2pb p50 %@ ms, cpu %@%%, %@ kbps, %@ frames encoded, %@ decode errors",
         r.label, sum[@"captured_fps"], sum[@"delivered_fps"], sum[@"f2pb_ms_p50"], sum[@"cpu_pct_one_core"],
         sum[@"bitrate_kbps"], sum[@"frames_encoded"], sum[@"decode_errors"]);
    if (r.summaryPath.length) {
      NSData *d = [NSJSONSerialization dataWithJSONObject:sum
                                                  options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                    error:nil];
      if (![d writeToFile:r.summaryPath atomically:YES]) hlog(@"cast: cannot write %@", r.summaryPath);
    }
  });
}

@end
