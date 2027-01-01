// One remote viewer's encoder session (#317, spec 2026-11-09-browser-remote-media decision 1: one VideoToolbox session
// per viewer). Owns one PBHEncoder; the daemon drives it through media control lines (tab.mm HandleMedia). Fed by the
// tab's PBHScreencast (screencast.h), which fans one decoded frame out to every session. Foundation + VideoToolbox only
// (no CEF): unit tested by tests/media_session_tests.mm. Main queue only.
#pragma once
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>

#import "encoder.h"

static const int kPBHMaxEncoderStartFailures = 3;

// The clock sessions and casts are paced by: CACurrentMediaTime, and a block on the main queue some seconds later.
CFTimeInterval PBHPacingNow();
void PBHPacingAfter(double seconds, dispatch_block_t block);
// Test seam: another clock (NULL, NULL = the real one).
void PBHSetPacingClockForTesting(CFTimeInterval (*now)(), void (*after)(double seconds, dispatch_block_t block));

typedef void (^PBHMediaOutput)(NSString *sid, NSData *avcc, PBHFrameInfo info);

@interface PBHMediaSession : NSObject
// maxPixels: the viewer's pixel budget (the encoder scales the cast down to it; 0 = cast size). output: every encoded
// frame of this session, main queue, never after invalidate.
- (instancetype)initWithSid:(NSString *)sid
                    bitrate:(int)bitrate
                        fps:(int)fps
                  maxPixels:(int)maxPixels
                     output:(PBHMediaOutput)output;
@property(nonatomic, readonly, copy) NSString *sid;
// A change restarts the encoder at the new size with a keyframe (PBHEncoder.maxPixels). H.264 is encoded smaller than this
// while the encoder drops frames at its size (pbh::DropGuard, #1528).
@property(nonatomic) int maxPixels;
@property(nonatomic, readonly) int bitrate, fps;
@property(nonatomic, readonly) BOOL ltrEnabled;
// HEVC 4:4:4 (encoder.h fullColour): set before the first frame.
@property(nonatomic) BOOL fullColour;
// Held (the daemon's viewer is backed up): frames are not encoded, the newest one is remembered as `dirty`.
@property(nonatomic) BOOL held;
// A frame was skipped while held: on release the caller re-encodes the latest frame (PBHScreencast encodeLatestFor:).
@property(nonatomic, readonly) BOOL dirty;
@property(nonatomic, readonly) BOOL invalidated;
// PBHPacingNow of the last frame handed to the encoder (0 = none): PBHScreencast paces encodeLatestFor: by it.
@property(nonatomic, readonly) CFTimeInterval lastEncodeAt;
// PBHScreencast's deferred encodeLatestFor: is scheduled (one at a time per session).
@property(nonatomic) BOOL latestPending;
- (void)encode:(CVPixelBufferRef)pb;  // content 0
// `content` = which picture this is (PBHFrameInfo.content). Skipped (dirty) while held; nothing after invalidate.
- (void)encode:(CVPixelBufferRef)pb content:(uint32_t)content;
// The content last handed to the encoder (0 = none), and whether a keyframe or refresh was asked since.
@property(nonatomic, readonly) uint32_t lastContent;
@property(nonatomic, readonly) BOOL recoveryAsked;
// Settled page (#1521, PBHScreencast): passes still to encode, and the encoder at pbh::SettleBitrate meanwhile (`bitrate`
// stays the viewer's).
@property(nonatomic) int passesLeft;
@property(nonatomic) BOOL settling;
// The page settled: encoded whole again if drops had shrunk it.
- (void)rest;
// The next frame starts over at another size, which takes the lossless still off the viewer's screen.
@property(nonatomic, readonly) BOOL resized;
// This viewer takes lossless stills; `stillContent` = the last one it was given (0 = none).
@property(nonatomic) BOOL stills;
@property(nonatomic) uint32_t stillContent;
- (void)requestKeyframe;
- (void)requestRefresh;
- (void)setRate:(int)bitrate fps:(int)fps;
// Tokens as sent in records (LTR token + 1); only ones this session issued since its last restart count (encoder.h).
- (NSUInteger)acknowledgeLTR:(NSArray<NSNumber *> *)tokens;
// Silent at once: frames still in the encoder are dropped (a stopped or replaced sid never gets another record).
- (void)invalidate;
// Frames in flight still come out (queued on main ahead of anything the caller queues next), then silent.
- (void)finish;
// Called once (main queue, later turn) when the encoder failed kPBHMaxEncoderStartFailures starts in a row (fullColour: one): the caller
// ends the session (ended `encoderFailed`). Never after invalidate.
@property(nonatomic, copy) void (^onFailed)(void);
// Live instances (stats `media_sessions`; a leak shows as a count that never drops).
@property(class, nonatomic, readonly) NSInteger liveCount;
@end
