// In-process DevTools protocol for one page (spike #315 cdp.mm, #322). See cast.h.
#import "cast.h"

#include <atomic>
#include <string>

#include "include/cef_devtools_message_observer.h"
#include "include/cef_registration.h"
#include "log.h"

extern "C" void PBHLogNS(NSString *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
  va_end(ap);
  pbh::Log("%s", s.UTF8String ?: "");
}

// One counter for every page: ids are unique across the host.
static int gNextId = 1;
static std::atomic<NSInteger> gLiveDevTools{0};

@interface PBHDevTools ()
- (void)result:(int)mid ok:(BOOL)ok bytes:(const void *)bytes size:(size_t)size;
- (void)event:(NSString *)method bytes:(const void *)params size:(size_t)size;
@end

namespace {

// CEF calls these on the browser's UI thread, which on macOS is the main thread. OnDevToolsMessage is left to the
// default (false), so CEF parses each message into a result or an event.
class Observer : public CefDevToolsMessageObserver {
 public:
  explicit Observer(PBHDevTools *owner) : owner_(owner) {}
  void OnDevToolsMethodResult(CefRefPtr<CefBrowser>, int mid, bool success, const void *result, size_t size) override {
    [owner_ result:mid ok:success bytes:result size:size];
  }
  void OnDevToolsEvent(CefRefPtr<CefBrowser>, const CefString &method, const void *params, size_t size) override {
    NSString *m = [NSString stringWithUTF8String:method.ToString().c_str()] ?: @"";
    [owner_ event:m bytes:params size:size];
  }

 private:
  __weak PBHDevTools *owner_;
  IMPLEMENT_REFCOUNTING(Observer);
};

}  // namespace

@implementation PBHDevTools {
  CefRefPtr<CefBrowser> browser_;
  // The observer stays registered only while this is held.
  CefRefPtr<CefRegistration> registration_;
  NSMutableDictionary<NSNumber *, void (^)(BOOL, NSData *)> *pending_;
}

+ (NSInteger)liveCount {
  return gLiveDevTools.load();
}

- (instancetype)initWithBrowser:(CefRefPtr<CefBrowser>)browser {
  if ((self = [super init])) {
    gLiveDevTools++;
    browser_ = browser;
    pending_ = [NSMutableDictionary dictionary];
    registration_ = browser->GetHost()->AddDevToolsMessageObserver(new Observer(self));
    [self send:@"Page.enable" params:nil];
  }
  return self;
}

- (int)send:(NSString *)method params:(NSDictionary *)params {
  return [self send:method params:params sessionId:nil then:nil];
}

- (int)send:(NSString *)method
       params:(NSDictionary *)params
    sessionId:(NSString *)sessionId
         then:(void (^)(BOOL, NSData *))then {
  if (_closed || !browser_ || !method.length) return 0;
  if (then && pending_.count >= kPBHMaxPendingCalls) return 0;
  int mid = gNextId++;
  if (gNextId <= 0) gNextId = 1;
  NSMutableDictionary *msg = [@{@"id" : @(mid), @"method" : method, @"params" : params ?: @{}} mutableCopy];
  if (sessionId.length) msg[@"sessionId"] = sessionId;
  NSData *d = [NSJSONSerialization dataWithJSONObject:msg options:0 error:nil];
  if (!d || !browser_->GetHost()->SendDevToolsMessage(d.bytes, d.length)) return 0;
  if (then) {
    pending_[@(mid)] = then;
    // No reply in time: the caller gets an error and the slot is freed.
    id stored = pending_[@(mid)];
    __weak PBHDevTools *weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kPBHCallTimeout * NSEC_PER_SEC)), dispatch_get_main_queue(),
                   ^{
                     PBHDevTools *s = weak;
                     if (!s) return;
                     void (^cb)(BOOL, NSData *) = s->pending_[@(mid)];
                     if (!cb || cb != stored) return;
                     [s->pending_ removeObjectForKey:@(mid)];
                     cb(NO, [@"{\"code\":-32000,\"message\":\"timed out\"}" dataUsingEncoding:NSUTF8StringEncoding]);
                   });
  }
  return mid;
}

- (NSUInteger)pendingCount {
  return pending_.count;
}

- (void)result:(int)mid ok:(BOOL)ok bytes:(const void *)bytes size:(size_t)size {
  void (^then)(BOOL, NSData *) = pending_[@(mid)];
  if (!then) return;  // a call nobody waits on (enables, acks)
  [pending_ removeObjectForKey:@(mid)];
  if (size > kPBHMaxReply) {
    then(NO, [@"{\"code\":-32000,\"message\":\"reply too large\"}" dataUsingEncoding:NSUTF8StringEncoding]);
    return;
  }
  then(ok, bytes && size ? [NSData dataWithBytes:bytes length:size] : [NSData dataWithBytes:"{}" length:2]);
}

- (void)event:(NSString *)method bytes:(const void *)params size:(size_t)size {
  if (_closed) return;
  if (self.onEvent) self.onEvent(method, params, size);
}

- (void)dealloc {
  gLiveDevTools--;
}

- (void)close {
  if (_closed) return;
  _closed = YES;
  self.onEvent = nil;  // breaks devtools -> block -> screencast -> devtools
  registration_ = nullptr;  // removes the observer
  browser_ = nullptr;
  // Callers waiting on a reply get an error now rather than never.
  NSDictionary<NSNumber *, void (^)(BOOL, NSData *)> *p = pending_;
  pending_ = [NSMutableDictionary dictionary];
  NSData *gone = [@"{\"message\":\"page closed\"}" dataUsingEncoding:NSUTF8StringEncoding];
  for (NSNumber *k in p) p[k](NO, gone);
}

@end
