// PBHMediaSession (#317). See media_session.h.
#import "media_session.h"

#import <QuartzCore/QuartzCore.h>

#include <algorithm>
#include <atomic>

#include "args.h"
#include "media_channel.h"

static std::atomic<NSInteger> gLiveSessions{0};

static CFTimeInterval (*gNow)() = NULL;
static void (*gAfter)(double, dispatch_block_t) = NULL;

CFTimeInterval PBHPacingNow() { return gNow ? gNow() : CACurrentMediaTime(); }

void PBHPacingAfter(double seconds, dispatch_block_t block) {
  if (gAfter) return gAfter(seconds, block);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}

void PBHSetPacingClockForTesting(CFTimeInterval (*now)(), void (*after)(double, dispatch_block_t)) {
  gNow = now;
  gAfter = after;
}

@implementation PBHMediaSession {
  PBHEncoder *encoder_;
  PBHMediaOutput output_;
  int bitrate_;
  int maxPixels_;
  pbh::DropGuard guard_;
  int frameW_, frameH_;  // of the last frame given to the encoder
  BOOL resized_;         // since that frame: the next one is a keyframe
  BOOL finishing_;  // finish: no new frames (the encoder would start a new session)
  BOOL failedReported_;
}

+ (NSInteger)liveCount {
  return gLiveSessions.load();
}

- (instancetype)initWithSid:(NSString *)sid
                    bitrate:(int)bitrate
                        fps:(int)fps
                  maxPixels:(int)maxPixels
                     output:(PBHMediaOutput)output {
  if ((self = [super init])) {
    gLiveSessions++;
    _sid = [sid copy];
    output_ = [output copy];
    bitrate_ = bitrate;
    maxPixels_ = maxPixels;
    // Weak: the encoder holds this block, the session holds the encoder.
    __weak PBHMediaSession *weak = self;
    encoder_ = [[PBHEncoder alloc] initWithBitrate:bitrate
                                               fps:fps
                                         maxPixels:maxPixels
                                            output:^(NSData *avcc, PBHFrameInfo info) {
                                              PBHMediaSession *s = weak;
                                              if (!s || s->_invalidated || !s->output_) return;
                                              s->output_(s->_sid, avcc, info);
                                              [s encodedFrame:NO];
                                            }];
    encoder_.onDropped = ^{
      [weak encodedFrame:YES];
    };
  }
  return self;
}

- (void)dealloc {
  gLiveSessions--;
  [encoder_ invalidate];
}

- (int)maxPixels {
  return maxPixels_;
}

- (void)setMaxPixels:(int)maxPixels {
  maxPixels_ = maxPixels;
  [self applySize];
}

// The size encoded without a limit of the guard's.
- (int)fullPixels {
  double area = std::min((double)frameW_ * frameH_, pbh::kMaxCastArea);
  return (int)(maxPixels_ > 0 ? std::min(area, (double)maxPixels_) : area);
}

- (void)applySize {
  int want = guard_.cap() > 0 ? (maxPixels_ > 0 ? std::min(maxPixels_, guard_.cap()) : guard_.cap()) : maxPixels_;
  if (encoder_.maxPixels == want) return;
  encoder_.maxPixels = want;
  resized_ = frameW_ > 0;
}

- (void)rest {
  if (!encoder_.fullColour && guard_.Rest()) [self applySize];
}

- (BOOL)resized {
  return resized_;
}

// A settled page's passes run at another rate, and their drops are harmless.
- (void)encodedFrame:(BOOL)dropped {
  if (_invalidated || finishing_ || _settling || encoder_.fullColour) return;
  int full = [self fullPixels], cap = guard_.cap();
  if (guard_.Encoded(dropped, bitrate_, cap > 0 ? std::min(cap, full) : full)) {
    PBHLogNS(@"media session %@: %d bit/s drops frames, %d -> %d px", _sid, bitrate_, cap > 0 ? cap : full, guard_.cap());
    [self applySize];
  }
}

- (int)bitrate {
  return bitrate_;
}

- (int)fps {
  return encoder_.fps;
}

- (BOOL)ltrEnabled {
  return encoder_.ltrEnabled;
}

- (BOOL)fullColour {
  return encoder_.fullColour;
}

- (void)setFullColour:(BOOL)fullColour {
  encoder_.fullColour = fullColour;
}

- (void)setHeld:(BOOL)held {
  _held = held;
}

// A resized session's keyframe goes at the plain rate: at the settled one it could be more than the link takes.
- (void)applyBitrate {
  int want = _settling && !resized_ ? static_cast<int>(pbh::SettleBitrate(bitrate_)) : bitrate_;
  if (encoder_.bitrate != want) encoder_.bitrate = want;
}

- (void)setSettling:(BOOL)settling {
  _settling = settling;
  [self applyBitrate];
}

- (void)encode:(CVPixelBufferRef)pb {
  [self encode:pb content:0];
}

- (void)encode:(CVPixelBufferRef)pb content:(uint32_t)content {
  if (_invalidated || finishing_ || !pb) return;
  if (_held) {
    _dirty = YES;
    return;
  }
  _dirty = NO;
  _lastEncodeAt = PBHPacingNow();
  _lastContent = content;
  frameW_ = (int)CVPixelBufferGetWidth(pb);
  frameH_ = (int)CVPixelBufferGetHeight(pb);
  _recoveryAsked = NO;
  resized_ = NO;
  [encoder_ encodePixelBuffer:pb content:content];
  // Full colour: the daemon goes on with H.264 at once, the viewer waits meanwhile.
  if (encoder_.startFailures >= (encoder_.fullColour ? 1 : kPBHMaxEncoderStartFailures) && !failedReported_ && _onFailed) {
    failedReported_ = YES;
    // Later turn: the caller removes this session, possibly from inside the cast's fan-out loop.
    __weak PBHMediaSession *weak = self;
    dispatch_async(dispatch_get_main_queue(), ^{
      PBHMediaSession *s = weak;
      if (s && !s->_invalidated && s->_onFailed) s->_onFailed();
    });
  }
}

- (void)requestKeyframe {
  _recoveryAsked = YES;
  [encoder_ requestKeyframe];
}

- (void)requestRefresh {
  _recoveryAsked = YES;
  [encoder_ requestRefresh];
}

- (void)setRate:(int)bitrate fps:(int)fps {
  bitrate_ = bitrate;
  [self applyBitrate];
  if (guard_.Rate(bitrate, [self fullPixels])) [self applySize];
  encoder_.fps = fps;
}

- (NSUInteger)acknowledgeLTR:(NSArray<NSNumber *> *)tokens {
  return _invalidated ? 0 : [encoder_ acknowledgeLTR:tokens];
}

- (void)invalidate {
  if (_invalidated) return;
  _invalidated = YES;
  output_ = nil;
  _onFailed = nil;
  [encoder_ invalidate];
}

- (void)finish {
  if (_invalidated || finishing_) return;
  finishing_ = YES;
  [encoder_ invalidate];  // in-flight output is dispatched to main now, ahead of the block below
  __weak PBHMediaSession *weak = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    [weak invalidate];
  });
}

@end
