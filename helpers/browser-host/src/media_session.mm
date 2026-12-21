// PBHMediaSession (#317). See media_session.h.
#import "media_session.h"

#import <QuartzCore/QuartzCore.h>

#include <atomic>

#include "media_channel.h"

static std::atomic<NSInteger> gLiveSessions{0};

@implementation PBHMediaSession {
  PBHEncoder *encoder_;
  PBHMediaOutput output_;
  int bitrate_;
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
    // Weak: the encoder holds this block, the session holds the encoder.
    __weak PBHMediaSession *weak = self;
    encoder_ = [[PBHEncoder alloc] initWithBitrate:bitrate
                                               fps:fps
                                         maxPixels:maxPixels
                                            output:^(NSData *avcc, PBHFrameInfo info) {
                                              PBHMediaSession *s = weak;
                                              if (!s || s->_invalidated || !s->output_) return;
                                              s->output_(s->_sid, avcc, info);
                                            }];
  }
  return self;
}

- (void)dealloc {
  gLiveSessions--;
  [encoder_ invalidate];
}

- (int)maxPixels {
  return encoder_.maxPixels;
}

- (void)setMaxPixels:(int)maxPixels {
  encoder_.maxPixels = maxPixels;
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

- (void)setHeld:(BOOL)held {
  _held = held;
}

- (void)applyBitrate {
  int want = _settling ? static_cast<int>(pbh::SettleBitrate(bitrate_)) : bitrate_;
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
  _lastEncodeAt = CACurrentMediaTime();
  _lastContent = content;
  _recoveryAsked = NO;
  [encoder_ encodePixelBuffer:pb content:content];
  if (encoder_.startFailures >= kPBHMaxEncoderStartFailures && !failedReported_ && _onFailed) {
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
