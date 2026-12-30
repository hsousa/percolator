// A tab's screencast (screencast.mm, #322 + #317). No CEF: the DevTools channel is a protocol (PBHDevTools, cast.h,
// conforms), so tests/media_session_tests.mm drives it with a fake. Main thread only.
#pragma once
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>

#import "encoder.h"
#import "media_session.h"

// What the screencast asks of the page (Page.captureScreenshot).
@protocol PBHCastChannel <NSObject>
// `then` gets the result (or error) as raw JSON; returns 0 (and never calls it) when the call couldn't be sent.
- (int)send:(NSString *)method
       params:(NSDictionary *)params
    sessionId:(NSString *)sessionId
         then:(void (^)(BOOL ok, NSData *json))then;
@end

// A settled page's lossless picture for one viewer: a PNG at the page's own pixels, showing `content`.
typedef void (^PBHStillOutput)(NSString *sid, NSData *png, int width, int height, uint32_t content);

// The surface the page shows (page_surface.h, #325), copied as BGRA pixels at most 60 times a second and fanned out to every
// encoder session (media_session.h): the media sessions of remote viewers (#317, by sid) and the `screencast` op's own run
// (an internal session named "op", never in the sid table: its frames only count, in `stats` and stop's summary). Each
// session's encoder scales down to its own budget. Copying starts with the first session and stops with the last.
// A frame equal to the last one is no change (a screenshot makes Chromium draw the same picture again). Settled
// pages (#1521, media_channel.h SettleBitrate/StillPacer): settleDelay after the last change every media session gets
// kSettlePasses more encodes of the last frame at a raised bitrate; a still (Page.captureScreenshot, PNG) follows for the
// sessions that take them.
@interface PBHScreencast : NSObject
- (instancetype)initWithDevTools:(id<PBHCastChannel>)devtools;
@property(nonatomic, copy) NSString *label;
@property(nonatomic) int bitrate;  // the op's bits/s (default 4 Mbit/s)
// The page's surface now, NULL = none yet. Asked for each frame: only the one on screen is safe to read.
@property(nonatomic, copy) IOSurfaceRef (^surface)(void);
@property(nonatomic) double resizeDelay;  // a new size is read once it has lasted, s (default 0.15; tests shorten it)
@property(nonatomic) double settleDelay;   // s after the last change (default pbh::kSettleDelay; tests move it)
// The colour space of the page's pixels, which are the display's. nil block or NULL = sRGB.
@property(nonatomic, copy) CGColorSpaceRef (^pageColorSpace)(void);
@property(nonatomic, copy) PBHStillOutput onStill;  // main thread
@property(nonatomic, readonly) BOOL casting;
// The op's encoded frames (AVCC, main queue). Unset: counted only.
@property(nonatomic, copy) PBHEncoderOutput onFrame;
// The page drew: the surface is another one, or has new pixels.
- (void)surfaceChanged;
// The `screencast` op: starts its run, or changes its box: the page is encoded at its device pixels, fitted in maxW x maxH.
- (void)startWithMaxW:(int)maxW maxH:(int)maxH;
// Ends the op's run; `done` (optional) gets its summary on the main queue once its frames in flight are out ({} when
// the op was not running). The cast keeps going while media sessions remain.
- (void)stop:(void (^)(NSDictionary *summary))done;
- (void)requestKeyframe;  // the op's run
// The op run's counters so far (empty when it is not running).
- (NSDictionary *)stats;
// Media sessions (#317). Adding a sid already present replaces that session (the old one is invalidated). The new
// session gets the page as it is at once (a still page draws no new frame).
- (void)addSession:(PBHMediaSession *)session;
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
