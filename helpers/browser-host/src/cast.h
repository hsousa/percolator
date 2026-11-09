// In-process DevTools channel (cdp.mm) and screencast -> H.264 (screencast.mm), ported from spike #315 for #322.
// Main thread (= CEF UI thread) only unless noted.
#pragma once
#import <Foundation/Foundation.h>

#include "include/cef_browser.h"

#import "encoder.h"
#import "screencast.h"

#pragma mark - In-process DevTools protocol (cdp.mm)

static const NSUInteger kPBHMaxPendingCalls = 64;
static const double kPBHCallTimeout = 30;
static const size_t kPBHMaxReply = 8 << 20;

// One page's DevTools channel, through CEF's in-process DevTools message API (SendDevToolsMessage + an observer): no
// remote debugging port is opened, so only the host (and its socket's owner) can drive the page. Message ids come from
// one counter shared by every page. CEF delivers results and events on the UI (main) thread; their JSON is parsed
// there (CEF parses each message into a result or an event before the observer sees it).
@interface PBHDevTools : NSObject <PBHCastChannel>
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
