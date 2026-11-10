// In-process DevTools channel (cdp.mm) and screencast -> H.264 (screencast.mm), ported from spike #315 for #322.
// Main thread (= CEF UI thread) only unless noted.
#pragma once
#import <Foundation/Foundation.h>

#include <functional>
#include <string>

#include "devtools_router.h"
#include "include/cef_browser.h"

#import "encoder.h"
#import "screencast.h"

#pragma mark - In-process DevTools protocol (cdp.mm)

static const NSUInteger kPBHMaxPendingCalls = 64;
static const double kPBHCallTimeout = 30;
static const size_t kPBHMaxReply = 8 << 20;

// One page's DevTools channel, through CEF's in-process DevTools message API (SendDevToolsMessage + an observer): no
// remote debugging port is opened, so only the host (and its socket's owner) can drive the page. Message ids come from
// one counter shared by every page. CEF delivers results and events on the UI (main) thread.
// Every page message first goes through the channel's DevToolsRouter (devtools_router.h, #415) as raw JSON: what it
// routes to the host is then parsed by CEF into a result or an event (onEvent, pending callbacks); what it routes to
// an open inspector goes to the inspector sink; the rest is dropped. Every host call goes through the router first: a
// swallowed `*.disable` is not sent and its `then` gets `{}` on the next main-queue turn.
@interface PBHDevTools : NSObject <PBHCastChannel>
- (instancetype)initWithBrowser:(CefRefPtr<CefBrowser>)browser;
// The inspector frontend (#415). open: the router starts tracking the inspector side; `sink` gets every message for the
// frontend (main thread). fromInspector: one frontend message (sent as the person: no cdp_policy). close: the
// router's close plan is sent as host, the sink dropped. close (the channel) drops the sink without a plan.
- (void)openInspector:(std::function<void(std::string)>)sink;
- (void)fromInspector:(const std::string &)message;
- (void)closeInspector;
@property(nonatomic, readonly) BOOL inspectorOpen;
- (pbh::RouterStats)routerStats;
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
