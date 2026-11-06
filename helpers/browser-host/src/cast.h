// In-process DevTools channel (cdp.mm) and screencast -> H.264 (screencast.mm), ported from spike #315 for #322.
// Main thread (= CEF UI thread) only unless noted.
#pragma once
#import <Foundation/Foundation.h>

#include "include/cef_browser.h"

#import "encoder.h"

#pragma mark - In-process DevTools protocol (cdp.mm)

static const NSUInteger kPBHMaxPendingCalls = 64;
static const double kPBHCallTimeout = 30;
static const size_t kPBHMaxReply = 8 << 20;

// One page's DevTools channel, through CEF's in-process DevTools message API (SendDevToolsMessage + an observer): no
// remote debugging port is opened, so only the host (and its socket's owner) can drive the page. Message ids come from
// one counter shared by every page. CEF delivers results and events on the UI (main) thread; their JSON is parsed
// there (CEF parses each message into a result or an event before the observer sees it).
@interface PBHDevTools : NSObject
- (instancetype)initWithBrowser:(CefRefPtr<CefBrowser>)browser;
// Every event, its params as raw JSON bytes (valid during the call only).
@property(nonatomic, copy) void (^onEvent)(NSString *method, const void *params, size_t size);
// Sends a method call; `then` (optional) gets the result or error as raw JSON. Returns the message id, 0 if it couldn't
// be sent (also when kPBHMaxPendingCalls calls with a `then` are in flight). A call with no reply after
// kPBHCallTimeout s gets a "timed out" error and frees its slot; a reply over kPBHMaxReply bytes is replaced by a
// "reply too large" error.
- (int)send:(NSString *)method
       params:(NSDictionary *)params
    sessionId:(NSString *)sessionId
         then:(void (^)(BOOL ok, NSData *json))then;
- (int)send:(NSString *)method params:(NSDictionary *)params;
@property(nonatomic, readonly) NSUInteger pendingCount;  // calls with a `then` in flight
// Closes the channel: observer removed, browser released, waiting callers get an error, onEvent cleared (it may
// capture the screencast, which holds this object).
- (void)close;
@property(nonatomic, readonly) BOOL closed;
// Live instances (stats op; a leak shows as a count that never drops after tabs close).
@property(class, nonatomic, readonly) NSInteger liveCount;
@end

#pragma mark - Screencast and H.264 (screencast.mm)

// Page.startScreencast (JPEG) -> decoded off the main thread into BGRA IOSurface pixel buffers (newest frame wins
// while one decodes) -> low-latency H.264 (encoder.h), paced to 60 frames a second; acks paced to 60 a second too.
// Encoded frames are counted, not delivered: frame transport to viewers is #317. Per-second stats go to the log.
@interface PBHScreencast : NSObject
- (instancetype)initWithDevTools:(PBHDevTools *)devtools;
@property(nonatomic, copy) NSString *label;
@property(nonatomic) int bitrate;  // bits/s (default 4 Mbit/s)
@property(nonatomic) int quality;  // JPEG quality asked of Chromium, 1...100 (default 85)
@property(nonatomic, readonly) BOOL casting;
// Called on the main queue for every encoded frame of the current cast (AVCC, see encoder.h). Unset: dropped (#317).
@property(nonatomic, copy) PBHEncoderOutput onFrame;
// Starts (or restarts, if already casting) at the page's size in device pixels, limited to maxW x maxH (the largest
// viewer's pixel budget).
- (void)startWithPixels:(NSSize)px maxW:(int)maxW maxH:(int)maxH;
// The page was resized: restart the screencast at the new size (debounced).
- (void)resize:(NSSize)px;
// Stops and finishes the encoder; `done` (optional) gets the run's summary on the main queue once frames in flight
// are out (numbers, label, sizes).
- (void)stop:(void (^)(NSDictionary *summary))done;
- (void)requestKeyframe;
// Current run counters so far (empty when not casting).
- (NSDictionary *)stats;
// A Page.screencastFrame event's params, raw (main thread).
- (void)frame:(NSData *)raw;
// Live instances (stats op).
@property(class, nonatomic, readonly) NSInteger liveCount;
@end
