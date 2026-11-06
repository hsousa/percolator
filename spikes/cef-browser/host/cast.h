// Shared between host.mm, cdp.mm and screencast.mm (#315, Task 6).
#pragma once
#import <Foundation/Foundation.h>

#include "include/cef_browser.h"

// host.mm: a host.log line (seconds since start, wall-clock ms, text).
void hlog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);

#pragma mark - In-process DevTools protocol (cdp.mm)

static const NSUInteger kPCEFMaxPendingCalls = 64;
static const double kPCEFCallTimeout = 30;
static const size_t kPCEFMaxReply = 8 << 20;  // under the client's 16 MB write queue

// One page's DevTools channel, through CEF's in-process DevTools message API
// (SendDevToolsMessage + an observer): no remote debugging port is opened,
// so only the host (and its socket's client) can drive the page. Message ids
// come from one counter shared by every page. Main thread only.
@interface PCEFDevTools : NSObject
- (instancetype)initWithBrowser:(CefRefPtr<CefBrowser>)browser;
// Every event, its params as raw JSON bytes (valid during the call only).
@property(nonatomic, copy) void (^onEvent)(NSString *method, const void *params, size_t size);
// Sends a method call; `then` (optional) gets the result or error as raw JSON.
// Returns the message id, 0 if it couldn't be sent (also when
// kPCEFMaxPendingCalls calls with a `then` are in flight). A call with no
// reply after kPCEFCallTimeout s gets a "timed out" error and frees its
// slot; a reply over kPCEFMaxReply bytes is replaced by a "reply too large"
// error.
- (int)send:(NSString *)method
       params:(NSDictionary *)params
    sessionId:(NSString *)sessionId
         then:(void (^)(BOOL ok, NSData *json))then;
- (int)send:(NSString *)method params:(NSDictionary *)params;
@property(nonatomic, readonly) NSUInteger pendingCount;  // calls with a `then` in flight
- (void)close;
@property(nonatomic, readonly) BOOL closed;
@end

// Parses raw DevTools JSON (NSNull if it isn't JSON).
id PCEFJSON(const void *bytes, size_t size);

#pragma mark - Screencast and H.264 (screencast.mm)

// Page.startScreencast (JPEG) → decoded off the main thread into BGRA
// IOSurface pixel buffers (newest frame wins while one decodes) → low-latency
// H.264 (encoder.h), paced to 60 frames a second. Acks are paced to 60 a
// second too. The encoded stream is written as Annex B to outPath; per-second
// stats go to host.log and a summary JSON to summaryPath when the cast stops.
@interface PCEFScreencast : NSObject
- (instancetype)initWithDevTools:(PCEFDevTools *)devtools;
@property(nonatomic, copy) NSString *outPath;      // nil: not written
@property(nonatomic, copy) NSString *summaryPath;  // nil: not written
@property(nonatomic, copy) NSString *label;
@property(nonatomic) int bitrate;  // bits/s (default 4 Mbit/s)
@property(nonatomic, readonly) BOOL casting;
// Starts (or restarts, if already casting) at the page's size in device
// pixels, limited to maxW x maxH (the largest viewer's pixel budget).
- (void)startWithPixels:(NSSize)px maxW:(int)maxW maxH:(int)maxH;
// The page was resized: restart the screencast at the new size (debounced).
- (void)resize:(NSSize)px;
// Stops, finishes the encoder, writes the summary.
- (void)stop;
- (void)requestKeyframe;
// A Page.screencastFrame event's params, raw (main thread).
- (void)frame:(NSData *)raw;
@end
