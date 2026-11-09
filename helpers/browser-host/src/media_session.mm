// PBHMediaSession (#317). See media_session.h.
#import "media_session.h"

#import <QuartzCore/QuartzCore.h>

#include <atomic>

static std::atomic<NSInteger> gLiveSessions{0};

@implementation PBHMediaSession {
  PBHEncoder *encoder_;
  PBHMediaOutput output_;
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
  return encoder_.bitrate;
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

- (void)encode:(CVPixelBufferRef)pb {
  if (_invalidated || finishing_ || !pb) return;
  if (_held) {
    _dirty = YES;
    return;
  }
  _dirty = NO;
  _lastEncodeAt = CACurrentMediaTime();
  [encoder_ encodePixelBuffer:pb];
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
  [encoder_ requestKeyframe];
}

- (void)requestRefresh {
  [encoder_ requestRefresh];
}

- (void)setRate:(int)bitrate fps:(int)fps {
  encoder_.bitrate = bitrate;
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
