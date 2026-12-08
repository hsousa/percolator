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
- (BOOL)raw:(const void *)bytes size:(size_t)size;
@end

namespace {

int NextMessageId() {
  int mid = gNextId++;
  if (gNextId <= 0) gNextId = 1;
  return mid;
}

// CEF calls these on the browser's UI thread, which on macOS is the main thread. OnDevToolsMessage routes the raw
// message (devtools_router.h): false lets CEF parse it into a result or an event for the host.
class Observer : public CefDevToolsMessageObserver {
 public:
  explicit Observer(PBHDevTools *owner) : owner_(owner) {}
  bool OnDevToolsMessage(CefRefPtr<CefBrowser>, const void *message, size_t size) override {
    PBHDevTools *o = owner_;
    return o ? [o raw:message size:size] : true;
  }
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
  pbh::DevToolsRouter router_;
  std::function<void(std::string)> inspectorSink_;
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
  int mid = NextMessageId();
  NSMutableDictionary *msg = [@{@"id" : @(mid), @"method" : method, @"params" : params ?: @{}} mutableCopy];
  if (sessionId.length) msg[@"sessionId"] = sessionId;
  NSData *d = [NSJSONSerialization dataWithJSONObject:msg options:0 error:nil];
  if (!d) return 0;
  // Two-phase (devtools_router.h): a `*.disable` the open inspector still needs is never sent and answered `{}`; the
  // host's domains change only once a call went out.
  std::string m = method.UTF8String ?: "";
  if (!sessionId.length && router_.WouldSwallowHost(m)) {
    router_.HostSwallowed(m);
    if (then) {
      dispatch_async(dispatch_get_main_queue(), ^{
        then(YES, [NSData dataWithBytes:"{}" length:2]);
      });
    }
    return mid;
  }
  // The waiter is registered BEFORE the send: a refused call can be answered from inside it. Such a reply is
  // handed on next turn, so `then` never runs before this returns.
  void (^stored)(BOOL, NSData *) = nil;
  __block BOOL sending = YES;
  if (then) {
    stored = ^(BOOL ok, NSData *data) {
      if (!sending) return then(ok, data);
      dispatch_async(dispatch_get_main_queue(), ^{
        then(ok, data);
      });
    };
    pending_[@(mid)] = stored;
  }
  BOOL sent = browser_->GetHost()->SendDevToolsMessage(d.bytes, d.length);
  sending = NO;
  if (!sent) {
    [pending_ removeObjectForKey:@(mid)];
    return 0;
  }
  if (!sessionId.length) {
    std::string p = "{}";
    if (pbh::DomainOf(m) == "Emulation") {  // kept to restore the host's override when an inspector closes
      NSData *pd = [NSJSONSerialization dataWithJSONObject:params ?: @{} options:0 error:nil];
      if (pd) p.assign(static_cast<const char *>(pd.bytes), pd.length);
    }
    router_.HostSent(m, p);
  }
  if (then) {
    // No reply in time: the caller gets an error and the slot is freed.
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

- (BOOL)raw:(const void *)bytes size:(size_t)size {
  if (_closed || !bytes) return YES;
  pbh::DevToolsRouter::Inbound in = router_.FromPage(std::string_view(static_cast<const char *>(bytes), size));
  if (in.to_inspector && inspectorSink_) inspectorSink_(std::move(*in.to_inspector));
  return in.to_host ? NO : YES;
}

- (BOOL)inspectorOpen {
  return router_.inspector_open();
}

- (pbh::RouterStats)routerStats {
  return router_.stats();
}

- (void)openInspector:(std::function<void(std::string)>)sink {
  if (_closed) return;
  inspectorSink_ = std::move(sink);
  router_.OpenInspector();
}

- (void)fromInspector:(const std::string &)message {
  if (_closed || !browser_ || !inspectorSink_) return;
  int hostId = NextMessageId();
  pbh::DevToolsRouter::Outbound out = router_.FromInspector(message, hostId);
  switch (out.kind) {
    case pbh::DevToolsRouter::Outbound::Kind::Send:
      if (!browser_->GetHost()->SendDevToolsMessage(out.message.data(), out.message.size())) {
        pbh::Log("devtools: inspector message not sent");
        if (std::optional<std::string> failed = router_.InspectorSendFailed(hostId)) inspectorSink_(std::move(*failed));
      }
      break;
    case pbh::DevToolsRouter::Outbound::Kind::Reply:
      inspectorSink_(std::move(out.message));
      break;
    case pbh::DevToolsRouter::Outbound::Kind::Drop:
      break;
  }
}

- (void)closeInspector {
  inspectorSink_ = nullptr;
  std::vector<std::pair<std::string, std::string>> plan = router_.CloseInspector();
  if (_closed || !browser_) return;
  // Sent as host, under host ids nobody waits on (their replies are dropped like any unclaimed host reply).
  for (const auto &[method, params] : plan) {
    std::string msg = "{\"id\":" + std::to_string(NextMessageId()) + ",\"method\":\"" + method + "\",\"params\":" + params + "}";
    browser_->GetHost()->SendDevToolsMessage(msg.data(), msg.size());
  }
}

- (void)dealloc {
  gLiveDevTools--;
}

- (void)close {
  if (_closed) return;
  _closed = YES;
  self.onEvent = nil;  // breaks devtools -> block -> screencast -> devtools
  inspectorSink_ = nullptr;
  registration_ = nullptr;  // removes the observer
  browser_ = nullptr;
  // Callers waiting on a reply get an error now rather than never.
  NSDictionary<NSNumber *, void (^)(BOOL, NSData *)> *p = pending_;
  pending_ = [NSMutableDictionary dictionary];
  NSData *gone = [@"{\"message\":\"page closed\"}" dataUsingEncoding:NSUTF8StringEncoding];
  for (NSNumber *k in p) p[k](NO, gone);
}

@end
