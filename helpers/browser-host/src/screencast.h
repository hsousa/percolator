// A tab's screencast (screencast.mm, #322 + #317). No CEF: the DevTools channel is a protocol (PBHDevTools, cast.h,
// conforms), so tests/media_session_tests.mm drives it with a fake. Main thread only.
#pragma once
#import <Foundation/Foundation.h>

#import "encoder.h"
#import "media_session.h"

// What the screencast sends to the page (Page.startScreencast, Page.stopScreencast, Page.screencastFrameAck).
@protocol PBHCastChannel <NSObject>
- (int)send:(NSString *)method params:(NSDictionary *)params;
// `then` gets the result (or error) as raw JSON; returns 0 (and never calls it) when the call couldn't be sent.
- (int)send:(NSString *)method
       params:(NSDictionary *)params
    sessionId:(NSString *)sessionId
         then:(void (^)(BOOL ok, NSData *json))then;
@end

// A settled page's lossless picture for one viewer: a PNG at the page's own pixels, showing `content`.
typedef void (^PBHStillOutput)(NSString *sid, NSData *png, int width, int height, uint32_t content);

// Page.startScreencast (JPEG, or PNG while a session is full colour: Chromium's JPEG is 4:2:0 at any quality, #1528)
// -> decoded off the main thread into BGRA IOSurface pixel buffers (newest frame wins
// while one decodes) -> fanned out, at most 60 frames a second, to every encoder session (media_session.h): the media
// sessions of remote viewers (#317, by sid) and the `screencast` op's own run (an internal session named "op", never
// in the sid table: its frames only count, in `stats` and stop's summary). Acks paced to 60 a second, also for frames
// arriving after a stop (Chromium counts unacked frames across a stop: a restarted cast would stall).
// Cast size: pbh::CastBox of the media sessions' maxPixels and the op's box over the page (media_channel.h
// CastSizer): the first session starts the cast at once, the last removal stops it at once, a changed box (sessions
// added/removed, page resized) restarts it debounced (restartDelay).
// A decoded frame equal to the last one is no change (a screenshot makes Chromium cast the same picture again). Settled
// pages (#1521, media_channel.h SettleBitrate/StillPacer): settleDelay after the last change every media session gets
// kSettlePasses more encodes of the last frame at a raised bitrate; a still (Page.captureScreenshot, PNG) follows for the
// sessions that take them.
@interface PBHScreencast : NSObject
- (instancetype)initWithDevTools:(id<PBHCastChannel>)devtools;
@property(nonatomic, copy) NSString *label;
@property(nonatomic) int bitrate;  // the op's bits/s (default 4 Mbit/s)
@property(nonatomic) int quality;  // JPEG quality asked of Chromium, 1...100 (default 85)
@property(nonatomic) BOOL lossless;  // the op's frames as PNG (a full-colour session always gets PNG)
@property(nonatomic) double restartDelay;  // debounce of a size change, s (default 0.15; tests shorten it)
@property(nonatomic) double settleDelay;   // s after the last change (default pbh::kSettleDelay; tests move it)
// The colour space of the page's pixels: Chromium casts display pixels as a JPEG without a profile. Main thread; nil block
// or NULL = sRGB.
@property(nonatomic, copy) CGColorSpaceRef (^pageColorSpace)(void);
@property(nonatomic, copy) PBHStillOutput onStill;  // main thread
@property(nonatomic, readonly) BOOL casting;
// The op's encoded frames (AVCC, main queue). Unset: counted only.
@property(nonatomic, copy) PBHEncoderOutput onFrame;
// The `screencast` op: starts its run (or changes its box, restarting at once) at the page's size in device pixels,
// limited to maxW x maxH.
- (void)startWithPixels:(NSSize)px maxW:(int)maxW maxH:(int)maxH;
// The page was resized: restart at the new size (debounced).
- (void)resize:(NSSize)px;
// Ends the op's run; `done` (optional) gets its summary on the main queue once its frames in flight are out ({} when
// the op was not running). The cast keeps going while media sessions remain.
- (void)stop:(void (^)(NSDictionary *summary))done;
- (void)requestKeyframe;  // the op's run
// The op run's counters so far (empty when it is not running).
- (NSDictionary *)stats;
// A Page.screencastFrame event's params, raw (main thread).
- (void)frame:(NSData *)raw;
// Media sessions (#317). Adding a sid already present replaces that session (the old one is invalidated). The first
// session starts the cast; on a running cast the new session is fed the latest frame at once (a still page sends no
// new frame). px: the page's size in device pixels (0x0 = keep the last known).
- (void)addSession:(PBHMediaSession *)session pagePixels:(NSSize)px;
// NO when unknown. The session is invalidated (silent at once); the last one (and no op run) stops the cast.
- (BOOL)removeSession:(NSString *)sid;
- (PBHMediaSession *)sessionNamed:(NSString *)sid;
@property(nonatomic, readonly) NSUInteger sessionCount;  // media sessions (the op's run not counted)
// Re-encodes the latest frame for that session (keyframe/refresh request or hold release on a still page). NO when
// there is no such session or no frame yet.
- (BOOL)encodeLatestFor:(NSString *)sid;
// Tab closing: every session invalidated, the op's run ended (no summary), the cast stopped.
- (void)stopAll;
// Live instances (stats op).
@property(class, nonatomic, readonly) NSInteger liveCount;
@end
