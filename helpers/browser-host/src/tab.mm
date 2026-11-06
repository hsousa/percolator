// Tabs (#322, ported from spike #315 host.mm): pbh::TabManager for real.
//
// One windowed Alloy browser per tab, a child of an invisible borderless PBHShadowWindow (alpha 0, ignores the mouse,
// sharingType none, ordered back only, never key/main). What a viewer shows is Chromium's own GPU-process CAContext:
// Chromium already displays it in our window through a CALayerHost, so the manager polls each window's layer tree
// (30 Hz) and emits `ctx{id,scale}` whenever the context id or backing scale changes.
//
// Ops (args are strings; numbers as decimal text; booleans "true"/"false"):
//   tab.create{id,url,w,h[,origin]}  reply {w,h} (adjusted size, points)
//   tab.destroy
//   nav{url[,origin]}  back/forward/reload[{origin}]
//   geometry{w,h[,scale][,x,y][,below]}  integral points, even device pixels; reply {w,h,backing}
//   input{type:event,d,x,y[,calls]} | input{type:text,calls} | input{type:focus,on}
//   zoom{level}  (Chromium zoom level, 0 = 100 %, |level| <= 10)
//   screencast{on[,quality][,maxw,maxh][,bitrate][,label]} | screencast{keyframe:"true"} | screencast{} (stats)
//   cdp{m}  m = {"method":…[,"params":{…}]} -> reply {m: {"result":…} | {"error":…}}
// Events: ctx, title{title}, url{url}, loading{loading,back,forward}, cursor{type}, text{sel,marked,rect},
//   key.unhandled{d}, cdp{m}, nav.blocked{url,reason,redirect}, tab.crashed{status,code} (+ PageClient's popup,
//   dialog, download.cancelled).
// Ops naming a tab whose browser does not exist yet (CreateBrowser is asynchronous) wait for it, in order.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

#include <cmath>
#include <cstdlib>
#include <functional>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "args.h"
#include "cdp_policy.h"
#include "include/cef_browser.h"
#import "cast.h"
#include "host_app.h"
#include "log.h"
#include "page_rules.h"
#include "policy.h"
#import "shadow_window.h"
#include "tab_manager.h"

namespace pbh {
namespace {

constexpr double kDefaultW = 1000, kDefaultH = 700;
constexpr double kMaxSide = 16384;  // points
constexpr double kMaxZoom = 10;
// Input limits (spike): base64 CGEvent bytes, recorded text calls, one call's text.
constexpr NSUInteger kMaxEventB64 = 16 << 10;
constexpr NSUInteger kMaxCalls = 64;
constexpr NSUInteger kMaxCallText = 16 << 10;
// DevTools: method/session id length; page events bigger than this aren't forwarded (a call's own reply always is).
constexpr NSUInteger kMaxCDPMethod = 256;
constexpr size_t kMaxCDPEvent = 1 << 20;
constexpr size_t kMaxCDPCall = 8 << 20;

class TabManagerImpl;
TabManagerImpl* gManager;  // one per process (MakeTabManager)

#pragma mark - Small helpers

NSString* NS(const std::string& s) { return [NSString stringWithUTF8String:s.c_str()] ?: @""; }
std::string Std(NSString* s) { return s.UTF8String ?: ""; }
std::string Str(const CefString& s) { return s.ToString(); }

const std::string* Arg(const StringMap& args, const char* key) {
  auto it = args.find(key);
  return it == args.end() ? nullptr : &it->second;
}

std::string Num(double v) {
  char b[64];
  snprintf(b, sizeof b, "%.15g", v);
  return b;
}

// JSON string literal for a short ASCII-ish value (DevTools method names).
std::string JsonString(const std::string& s) {
  std::string o = "\"";
  for (unsigned char c : s) {
    if (c == '"' || c == '\\') {
      o += '\\';
      o += static_cast<char>(c);
    } else if (c < 0x20) {
      char b[8];
      snprintf(b, sizeof b, "\\u%04x", c);
      o += b;
    } else {
      o += static_cast<char>(c);
    }
  }
  return o + "\"";
}

std::string Raw(const void* bytes, size_t size) {
  return bytes && size ? std::string(static_cast<const char*>(bytes), size) : std::string("{}");
}

StringMap Stringify(NSDictionary* d) {
  StringMap m;
  for (id k in d) {
    if (![k isKindOfClass:NSString.class]) continue;
    id v = d[k];
    if ([v isKindOfClass:NSString.class]) m[Std(k)] = Std(v);
    else if ([v isKindOfClass:NSNumber.class]) m[Std(k)] = Std([v stringValue]);
  }
  return m;
}

#pragma mark - Layer finder

// Chromium's CALayerHost (private QuartzCore class) under the window's content layer.
CALayer* FindLayerHost(CALayer* l) {
  static Class cls = NSClassFromString(@"CALayerHost");
  if (!cls || !l) return nil;
  if ([l isKindOfClass:cls]) return l;
  for (CALayer* s in l.sublayers) {
    if (CALayer* h = FindLayerHost(s)) return h;
  }
  return nil;
}

NSView* FindView(NSView* v, NSString* name) {
  if ([NSStringFromClass(v.class) containsString:name]) return v;
  for (NSView* s in v.subviews) {
    if (NSView* f = FindView(s, name)) return f;
  }
  return nil;
}

NSString* CGBase64(NSEvent* e) {
  if (!e.CGEvent) return nil;
  NSData* d = CFBridgingRelease(CGEventCreateData(kCFAllocatorDefault, e.CGEvent));
  return [d base64EncodedStringWithOptions:0];
}

NSNumber* JNum(id v) { return [v isKindOfClass:NSNumber.class] ? v : nil; }
NSString* JStr(id v) { return [v isKindOfClass:NSString.class] ? v : nil; }
NSArray* JArr(id v) { return [v isKindOfClass:NSArray.class] ? v : nil; }

void PushTextState(NSView<NSTextInputClient>* web);

}  // namespace
}  // namespace pbh

#pragma mark - Event proxy

// AppKit has no public constructor for scroll or gesture NSEvents, and one decoded from CGEvent bytes has no window
// and a screen-space location. This stand-in answers those from the tab window and forwards everything else (phase,
// momentumPhase, precise deltas, magnification, CGEvent) untouched.
@interface PBHEventProxy : NSProxy
@property(strong) NSEvent* target;
@property(weak) NSWindow* win;
@property NSPoint loc;
@end
@implementation PBHEventProxy
- (NSMethodSignature*)methodSignatureForSelector:(SEL)sel {
  return [_target methodSignatureForSelector:sel];
}
- (void)forwardInvocation:(NSInvocation*)inv {
  [inv invokeWithTarget:_target];
}
- (NSPoint)locationInWindow {
  return _loc;
}
- (NSWindow*)window {
  return _win;
}
- (NSInteger)windowNumber {
  return _win.windowNumber;
}
- (BOOL)isKindOfClass:(Class)c {
  return [_target isKindOfClass:c];
}
@end

#pragma mark - Text input replay

// The host is never the active app, so the real text input system (dead keys, IME, Press-and-Hold) can't run here.
// The viewer runs interpretKeyEvents itself and sends the NSTextInputClient calls it made with each key; this context
// replays them into Chromium's view from inside its own keyDown, where the real context would have made them.
static NSArray<NSDictionary*>* gPendingCalls;

static NSRange RangeFrom(id v) {
  NSArray* a = pbh::JArr(v);
  NSNumber *l = a.count == 2 ? pbh::JNum(a[0]) : nil, *n = a.count == 2 ? pbh::JNum(a[1]) : nil;
  if (!l || !n || n.longLongValue < 0) return NSMakeRange(NSNotFound, 0);
  long long loc = l.longLongValue;
  return NSMakeRange(loc < 0 ? NSNotFound : (NSUInteger)loc, (NSUInteger)n.longLongValue);
}

// doCommandBySelector: from the viewer only for Cocoa's standard editing commands (cdp_policy.h); anything else is
// dropped, so a client can't make the host perform an arbitrary selector.
static BOOL AllowedCommand(NSString* name) {
  if (!name || ![name hasSuffix:@":"]) return NO;
  return pbh::IsAllowedEditingCommand(pbh::Std([name substringToIndex:name.length - 1]), true);
}

static void ApplyCalls(NSView<NSTextInputClient>* web, NSArray* calls) {
  if (!web || !calls) return;
  if (calls.count > pbh::kMaxCalls) {
    pbh::Log("text: %lu calls, over the limit, dropped", static_cast<unsigned long>(calls.count));
    return;
  }
  for (id item in calls) {
    if (![item isKindOfClass:NSDictionary.class]) continue;
    NSDictionary* c = item;
    NSString* k = pbh::JStr(c[@"op"]);
    NSString* s = pbh::JStr(c[@"s"]) ?: @"";
    if (s.length > pbh::kMaxCallText) continue;
    if ([k isEqualToString:@"insert"] && [web respondsToSelector:@selector(insertText:replacementRange:)]) {
      [web insertText:s replacementRange:RangeFrom(c[@"r"])];
    } else if ([k isEqualToString:@"mark"] &&
               [web respondsToSelector:@selector(setMarkedText:selectedRange:replacementRange:)]) {
      [web setMarkedText:s selectedRange:RangeFrom(c[@"sel"]) replacementRange:RangeFrom(c[@"r"])];
    } else if ([k isEqualToString:@"unmark"] && [web respondsToSelector:@selector(unmarkText)]) {
      [web unmarkText];
    } else if ([k isEqualToString:@"cmd"]) {
      NSString* sel = pbh::JStr(c[@"sel"]);
      if (!AllowedCommand(sel)) {
        pbh::Log("text: command %s not allowed, dropped", sel ? sel.UTF8String : "(none)");
        continue;
      }
      if ([web respondsToSelector:@selector(doCommandBySelector:)]) [web doCommandBySelector:NSSelectorFromString(sel)];
    }
  }
}

@interface PBHReplayInputContext : NSTextInputContext
@end
@implementation PBHReplayInputContext
- (BOOL)handleEvent:(NSEvent*)event {
  NSArray* calls = gPendingCalls;
  gPendingCalls = nil;
  if (!calls.count) return NO;  // no text: Chromium handles the key raw
  ApplyCalls((NSView<NSTextInputClient>*)self.client, calls);
  return YES;
}
- (void)activate {
}
- (void)deactivate {
}
- (void)discardMarkedText {
}
- (void)invalidateCharacterCoordinates {
  pbh::PushTextState((NSView<NSTextInputClient>*)self.client);
}
@end

static id ReplayInputContext(id self, SEL) {
  static char key;
  PBHReplayInputContext* c = objc_getAssociatedObject(self, &key);
  if (!c) {
    c = [[PBHReplayInputContext alloc] initWithClient:self];
    objc_setAssociatedObject(self, &key, c, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  return c;
}

// Per class, permanent, installed on the first lookup of the web view.
static void InstallReplayInputContext(NSView* web) {
  static BOOL done;
  if (done || !web) return;
  done = YES;
  Method m = class_getInstanceMethod(web.class, @selector(inputContext));
  if (!m) {
    pbh::Log("input context: %s has no inputContext method, not replaced (text input will not replay)",
             NSStringFromClass(web.class).UTF8String);
    return;
  }
  class_replaceMethod(web.class, @selector(inputContext), (IMP)ReplayInputContext, method_getTypeEncoding(m));
  pbh::Log("input context replaced on %s", NSStringFromClass(web.class).UTF8String);
}

namespace pbh {
namespace {

#pragma mark - Tab

// A request waiting for its tab's browser (OnAfterCreated).
struct PendingOp {
  std::function<void()> run;
  ReplyFn reply;  // answered with unknownTab if the tab closes first (null: already answered)
};

struct Tab final : PageObserver {
  TabManagerImpl* mgr = nullptr;
  std::string id;
  CefRefPtr<PageClient> client;
  CefRefPtr<CefBrowser> browser;
  PBHShadowWindow* window = nil;
  uint32_t lastCtx = 0;
  double lastBacking = 0;
  bool closing = false;  // tab.destroy / quit: close as soon as the browser exists
  bool cdpEvents = false;  // the owner sent a cdp call on this tab: forward page events
  std::vector<PendingOp> pending;
  __weak NSView* mouseTarget = nil;  // hit view of the last mouse down
  PBHDevTools* devtools = nil;
  PBHScreencast* cast = nil;

  // PageObserver
  void OnAfterCreated(CefRefPtr<CefBrowser> b) override;
  bool DoClose(CefRefPtr<CefBrowser> b) override;
  void OnBeforeClose(CefRefPtr<CefBrowser> b) override;
  void OnTitleChange(CefRefPtr<CefBrowser>, const CefString& title) override;
  void OnAddressChange(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, const CefString& url) override;
  void OnLoadingStateChange(CefRefPtr<CefBrowser>, bool loading, bool back, bool forward) override;
  bool OnCursorChange(CefRefPtr<CefBrowser>, cef_cursor_type_t type) override;
  bool OnKeyEvent(CefRefPtr<CefBrowser> b, const CefKeyEvent& event, CefEventHandle os) override;
  void OnRenderProcessTerminated(CefRefPtr<CefBrowser>, cef_termination_status_t status, int code,
                                 const CefString& error) override;
  void OnNavigationBlocked(CefRefPtr<CefBrowser>, const std::string& url, Verdict v, bool redirect) override;

  void Emit(const char* event, const StringMap& data);
  // false: the wait queue is full (reply kCodeBusy instead of WhenReady).
  bool CanQueue() const { return browser || pending.size() < kMaxQueuedOps; }
  // Runs now if the browser exists, else after OnAfterCreated (callers check CanQueue first).
  void WhenReady(ReplyFn reply, std::function<void()> run) {
    if (browser) {
      run();
    } else {
      pending.push_back({std::move(run), std::move(reply)});
    }
  }
  NSView* WebView() {
    NSView* v = window ? FindView(window.contentView, @"RenderWidgetHostViewCocoa") : nil;
    InstallReplayInputContext(v);
    return v;
  }
  NSSize Pixels() {
    NSSize pt = window.contentView.bounds.size;
    double s = window.backingScaleFactor ?: 2;
    return NSMakeSize(std::round(pt.width * s), std::round(pt.height * s));
  }
  void Close();
  void PollLayer();
  void StartDevTools();
  void Replay(const StringMap& args, OpReply* r);
};

#pragma mark - Manager

class TabManagerImpl final : public TabManager {
 public:
  explicit TabManagerImpl(EventSink* sink) : sink_(sink) { gManager = this; }

  EventSink* sink() { return sink_; }

  void Handle(const Request& req, ReplyFn reply) override {
    if (req.op == "tab.create") return Create(req, std::move(reply));
    if (req.tab.empty()) return reply(OpReply::Error(kCodeInvalidRequest, req.op + " needs a tab"));
    auto it = tabs_.find(req.tab);
    if (it == tabs_.end()) return reply(OpReply::Error(kCodeUnknownTab, "no tab " + req.tab));
    Tab* t = it->second.get();
    const StringMap& a = req.args;
    // An agent drives the page over cdp: Agent from now on, whatever the call (refused, malformed, queued).
    if (GivesAgentControl(req.op)) t->client->AgentControl();
    if (req.op == "tab.destroy") {
      Log("tab %s: destroy", t->id.c_str());
      std::unique_ptr<Tab> owned = std::move(it->second);
      tabs_.erase(it);
      Tab* raw = owned.get();
      closing_[raw] = std::move(owned);
      raw->Close();
      return reply(OpReply::Ok());
    }
    if (req.op == "nav") return Nav(t, a, std::move(reply));
    if (req.op == "back" || req.op == "forward" || req.op == "reload") return History(t, req.op, a, std::move(reply));
    if (req.op == "geometry") return Geometry(t, a, std::move(reply));
    if (req.op == "input") {
      OpReply r = OpReply::Ok();
      if (!t->browser) return reply(OpReply::Error(kCodeInvalidRequest, "tab has no page yet"));
      t->Replay(a, &r);
      return reply(r);
    }
    if (req.op == "zoom") return Zoom(t, a, std::move(reply));
    if (req.op == "screencast") return Screencast(t, a, std::move(reply));
    if (req.op == "cdp") return Cdp(t, a, std::move(reply));
    reply(OpReply::Error(kCodeUnknownOp, "unknown op " + req.op));
  }

  void CloseAll() override {
    quitting_ = true;
    [poller_ invalidate];
    poller_ = nil;
    std::vector<Tab*> all;
    for (auto& [id, t] : tabs_) all.push_back(t.get());
    for (auto& [raw, t] : closing_) all.push_back(raw);
    for (auto& [id, t] : tabs_) closing_[t.get()] = std::move(t);
    tabs_.clear();
    for (Tab* t : all) t->Close();
  }

  StringMap Stats() override {
    uint64_t blocked = 0;
    for (auto& [id, t] : tabs_) blocked += t->client->blocked_resources();
    return {{"tabs", std::to_string(tabs_.size())},
            {"closing", std::to_string(closing_.size())},
            {"devtools", std::to_string(static_cast<long>(PBHDevTools.liveCount))},
            {"screencasts", std::to_string(static_cast<long>(PBHScreencast.liveCount))},
            {"resources_blocked", std::to_string(blocked)}};
  }

  // OnBeforeClose: the browser is gone; the Tab is freed on the next turn (its PageClient is still in a callback).
  void Closed(Tab* t) {
    auto it = closing_.find(t);
    if (it == closing_.end()) {
      // Closed without tab.destroy (cannot happen with our clients: Chromium closes only on request). Forget it.
      for (auto i = tabs_.begin(); i != tabs_.end(); ++i) {
        if (i->second.get() == t) {
          closing_[t] = std::move(i->second);
          tabs_.erase(i);
          break;
        }
      }
      it = closing_.find(t);
      if (it == closing_.end()) return;
    }
    std::shared_ptr<Tab> doomed(std::move(it->second));
    closing_.erase(it);
    dispatch_async(dispatch_get_main_queue(), ^{
      (void)doomed;  // released here
    });
  }

  void EnsurePoller() {
    if (poller_ || quitting_) return;
    // Chromium's context id changes when the GPU process recreates the surface (navigation, resize to a new size
    // class, GPU restart): poll.
    poller_ = [NSTimer scheduledTimerWithTimeInterval:1.0 / 30
                                              repeats:YES
                                                block:^(NSTimer*) {
                                                  for (auto& [id, t] : tabs_) t->PollLayer();
                                                }];
  }

  Tab* TabForWindow(NSWindow* w) {
    for (auto& [id, t] : tabs_) {
      if (t->window == w) return t.get();
    }
    return nullptr;
  }

 private:
  void Create(const Request& req, ReplyFn reply) {
    const StringMap& a = req.args;
    std::string id = Arg(a, "id") ? *Arg(a, "id") : req.tab;
    if (id.empty()) return reply(OpReply::Error(kCodeInvalidRequest, "tab.create needs an id"));
    if (tabs_.count(id)) return reply(OpReply::Error(kCodeTabExists, "tab " + id + " already exists"));
    if (tabs_.size() + closing_.size() >= kMaxTabs) {  // closing tabs still hold a browser
      return reply(OpReply::Error(kCodeTabLimit, "at most " + std::to_string(kMaxTabs) + " tabs"));
    }
    Origin origin;
    if (!OriginArg(a, Origin::Person, &origin)) return reply(OpReply::Error(kCodeInvalidRequest, "bad origin"));
    double w = kDefaultW, h = kDefaultH;
    bool hw, hh;
    if (!NumArg(a, "w", &w, &hw) || !NumArg(a, "h", &h, &hh) || !(w >= 1 && w <= kMaxSide && h >= 1 && h <= kMaxSide)) {
      return reply(OpReply::Error(kCodeInvalidRequest, "w/h must be 1...16384"));
    }
    std::string url = Arg(a, "url") ? *Arg(a, "url") : "";
    if (url.empty()) {
      url = "about:blank";  // the host's own blank page: not a navigation anyone asked for
    } else if (Verdict v = ClassifyUrl(url, origin); v != Verdict::Allow) {
      Log("tab %s: create refused (%s)", id.c_str(), VerdictReason(v));
      return reply(OpReply::Error(kCodeBlocked, VerdictReason(v)));
    }
    double scale = NSScreen.mainScreen.backingScaleFactor ?: 2;
    w = EvenPoints(w, scale);
    h = EvenPoints(h, scale);

    auto t = std::make_unique<Tab>();
    t->mgr = this;
    t->id = id;
    PBHShadowWindow* win = [[PBHShadowWindow alloc] initWithContentRect:NSMakeRect(0, 0, w, h)
                                                              styleMask:NSWindowStyleMaskBorderless
                                                                backing:NSBackingStoreBuffered
                                                                  defer:NO];
    win.releasedWhenClosed = NO;
    win.alphaValue = 0;
    win.ignoresMouseEvents = YES;
    win.hasShadow = NO;
    win.opaque = NO;
    win.sharingType = NSWindowSharingNone;
    win.excludedFromWindowsMenu = YES;
    win.collectionBehavior = NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle |
                             NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorCanJoinAllSpaces;
    win.contentView.wantsLayer = YES;
    [win orderBack:nil];
    t->window = win;
    t->client = new PageClient(id, origin, sink_, t.get());
    if (url == "about:blank") t->client->AllowInitialBlank();

    CefWindowInfo info;
    info.SetAsChild((__bridge CefWindowHandle)win.contentView, CefRect(0, 0, static_cast<int>(w), static_cast<int>(h)));
    info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
    CefBrowserSettings bs;
    Log("tab %s: create %.0fx%.0f origin %s", id.c_str(), w, h, origin == Origin::Agent ? "agent" : "person");
    if (!CefBrowserHost::CreateBrowser(info, t->client, url, bs, nullptr, nullptr)) {
      t->client->DetachObserver();
      [win orderOut:nil];
      return reply(OpReply::Error(kCodeInvalidRequest, "CreateBrowser failed"));
    }
    BrowserRegistry::Added();  // until OnBeforeClose: a quit now waits for this browser too
    tabs_[id] = std::move(t);
    EnsurePoller();
    reply(OpReply::Ok({{"w", Num(w)}, {"h", Num(h)}}));
  }

  void Nav(Tab* t, const StringMap& a, ReplyFn reply) {
    const std::string* url = Arg(a, "url");
    Origin origin;
    if (!url || url->empty()) return reply(OpReply::Error(kCodeInvalidRequest, "nav needs a url"));
    if (!OriginArg(a, Origin::Person, &origin)) return reply(OpReply::Error(kCodeInvalidRequest, "bad origin"));
    if (Verdict v = ClassifyUrl(*url, origin); v != Verdict::Allow) {
      Log("tab %s: nav refused (%s, origin %s)", t->id.c_str(), VerdictReason(v),
          origin == Origin::Agent ? "agent" : "person");
      return reply(OpReply::Error(kCodeBlocked, VerdictReason(v)));
    }
    if (!t->CanQueue()) return reply(OpReply::Error(kCodeBusy, "too many ops before the page exists"));
    t->client->RequestOrigin(origin);  // Agent now; Person from the next main-frame navigation (page_rules.h)
    std::string u = *url;
    t->WhenReady(nullptr, [t, u] { t->browser->GetMainFrame()->LoadURL(u); });
    reply(OpReply::Ok());
  }

  void History(Tab* t, const std::string& op, const StringMap& a, ReplyFn reply) {
    Origin origin;
    if (!OriginArg(a, t->client->origin(), &origin)) return reply(OpReply::Error(kCodeInvalidRequest, "bad origin"));
    if (!t->CanQueue()) return reply(OpReply::Error(kCodeBusy, "too many ops before the page exists"));
    t->client->RequestOrigin(origin);
    t->WhenReady(nullptr, [t, op] {
      if (op == "back") t->browser->GoBack();
      else if (op == "forward") t->browser->GoForward();
      else t->browser->Reload();
    });
    reply(OpReply::Ok());
  }

  void Geometry(Tab* t, const StringMap& a, ReplyFn reply) {
    double w = 0, h = 0, scale = t->window.backingScaleFactor ?: 2, x = 0, y = 0, below = 0;
    bool hw, hh, hs, hx, hy, hb;
    if (!NumArg(a, "w", &w, &hw) || !NumArg(a, "h", &h, &hh) || !NumArg(a, "scale", &scale, &hs) ||
        !NumArg(a, "x", &x, &hx) || !NumArg(a, "y", &y, &hy) || !NumArg(a, "below", &below, &hb) || !hw || !hh ||
        !(w >= 1 && w <= kMaxSide && h >= 1 && h <= kMaxSide) || !(scale >= 1 && scale <= 4) || hx != hy ||
        std::fabs(x) > 1e6 || std::fabs(y) > 1e6) {
      return reply(OpReply::Error(kCodeInvalidRequest, "geometry needs w,h (1...16384) [scale 1...4] [x,y]"));
    }
    w = EvenPoints(w, scale);
    h = EvenPoints(h, scale);
    NSRect f = t->window.frame;
    // Screen origin optional (bottom-left, points).
    NSPoint o = hx ? NSMakePoint(std::round(x), std::round(y)) : f.origin;
    [t->window setFrame:NSMakeRect(o.x, o.y, w, h) display:NO];
    if (hb && below > 0) [t->window orderWindow:NSWindowBelow relativeTo:static_cast<NSInteger>(below)];
    if (t->browser) t->browser->GetHost()->WasResized();
    t->PollLayer();
    [t->cast resize:t->Pixels()];
    reply(OpReply::Ok({{"w", Num(w)}, {"h", Num(h)}, {"backing", Num(t->window.backingScaleFactor)}}));
  }

  void Zoom(Tab* t, const StringMap& a, ReplyFn reply) {
    double level = 0;
    bool has;
    if (!NumArg(a, "level", &level, &has) || !has || std::fabs(level) > kMaxZoom) {
      return reply(OpReply::Error(kCodeInvalidRequest, "zoom needs level (-10...10)"));
    }
    if (!t->CanQueue()) return reply(OpReply::Error(kCodeBusy, "too many ops before the page exists"));
    t->WhenReady(nullptr, [t, level] { t->browser->GetHost()->SetZoomLevel(level); });
    reply(OpReply::Ok());
  }

  void Screencast(Tab* t, const StringMap& a, ReplyFn reply) {
    // Before the browser exists there is no DevTools channel: wait for it.
    if (!t->cast) {
      if (!t->CanQueue()) return reply(OpReply::Error(kCodeBusy, "too many ops before the page exists"));
      StringMap args = a;
      t->WhenReady(reply, [this, t, args, reply] { Screencast(t, args, reply); });
      return;
    }
    const std::string* on = Arg(a, "on");
    const std::string* key = Arg(a, "keyframe");
    if (key && *key == "true") [t->cast requestKeyframe];
    if (!on) return reply(OpReply::Ok(Stringify([t->cast stats])));
    if (*on == "false") {
      [t->cast stop:^(NSDictionary* summary) {
        reply(OpReply::Ok(Stringify(summary)));
      }];
      return;
    }
    if (*on != "true") return reply(OpReply::Error(kCodeInvalidRequest, "on must be true or false"));
    double mw = 4096, mh = 4096, quality = 85, bitrate = t->cast.bitrate;
    bool p1, p2, p3, p4;
    if (!NumArg(a, "maxw", &mw, &p1) || !NumArg(a, "maxh", &mh, &p2) || !NumArg(a, "quality", &quality, &p3) ||
        !NumArg(a, "bitrate", &bitrate, &p4) || !(mw >= 1 && mh >= 1 && mw <= 4096 && mh <= 4096) ||
        !(quality >= 1 && quality <= 100) || !(bitrate >= 100000 && bitrate <= 100000000)) {
      return reply(OpReply::Error(kCodeInvalidRequest, "maxw/maxh 1...4096, quality 1...100, bitrate 1e5...1e8"));
    }
    // The H.264 encoder takes at most a 4K frame's area (4096x2304): a larger budget is scaled into it (aspect kept,
    // even), so the screencast never sends more pixels than get encoded.
    if (mw * mh > 4096.0 * 2304.0) {
      double k = std::sqrt(4096.0 * 2304.0 / (mw * mh));
      mw = std::max(2.0, static_cast<double>(static_cast<int>(mw * k) & ~1));
      mh = std::max(2.0, static_cast<double>(static_cast<int>(mh * k) & ~1));
    }
    if (!t->cast.casting) {
      NSString* label = Arg(a, "label") ? NS(*Arg(a, "label")) : NS(t->id);
      t->cast.label = label.length <= 64 ? label : [label substringToIndex:64];
      t->cast.bitrate = static_cast<int>(bitrate);
    }
    t->cast.quality = static_cast<int>(quality);
    [t->cast startWithPixels:t->Pixels() maxW:static_cast<int>(mw) maxH:static_cast<int>(mh)];
    reply(OpReply::Ok({{"casting", "true"}, {"maxw", Num(mw)}, {"maxh", Num(mh)}}));
  }

  // cdp_policy.h CdpRefusal on the parsed call; refusals get {"error":{code,message}} like a DevTools error.
  static NSDictionary* CdpRefusalFor(NSString* method, NSDictionary* params, BOOL hasSession, Origin origin) {
    CdpCall call;
    call.method = Std(method);
    call.has_session = hasSession;
    if (NSString* url = JStr(params[@"url"])) {
      call.has_url = true;
      call.url = Std(url);
    }
    if (id commands = params[@"commands"]) {
      call.has_commands = true;
      NSArray* list = JArr(commands);
      call.commands_ok = list != nil && list.count <= 64;
      for (id c in list) {
        NSString* name = JStr(c);
        if (!name) {
          call.commands_ok = false;
          break;
        }
        call.commands.push_back(Std(name));
      }
    }
    std::optional<CdpError> err = CdpRefusal(call, origin);
    if (!err) return nil;
    return @{@"code" : @(err->code), @"message" : NS(err->message)};
  }

  static void CdpReplyJson(const ReplyFn& reply, NSDictionary* error) {
    NSData* d = [NSJSONSerialization dataWithJSONObject:@{@"error" : error} options:0 error:nil];
    reply(OpReply::Ok({{"m", d ? std::string(static_cast<const char*>(d.bytes), d.length) : "{\"error\":{}}"}}));
  }

  void Cdp(Tab* t, const StringMap& a, ReplyFn reply) {
    const std::string* raw = Arg(a, "m");
    if (!raw || raw->size() > kMaxCDPCall) return reply(OpReply::Error(kCodeInvalidRequest, "cdp needs m (JSON)"));
    NSData* d = [NSData dataWithBytes:raw->data() length:raw->size()];
    id parsed = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    NSDictionary* m = [parsed isKindOfClass:NSDictionary.class] ? parsed : nil;
    NSString* method = JStr(m[@"method"]);
    id params = m[@"params"];
    NSString* session = m[@"sessionId"] ? JStr(m[@"sessionId"]) : nil;
    if (!m || !method.length || method.length > kMaxCDPMethod || (params && ![params isKindOfClass:NSDictionary.class]) ||
        (m[@"sessionId"] && (!session || session.length > kMaxCDPMethod))) {
      return reply(OpReply::Error(kCodeInvalidRequest, "malformed cdp call"));
    }
    if (NSDictionary* err = CdpRefusalFor(method, params, m[@"sessionId"] != nil, t->client->origin())) {
      Log("tab %s: cdp %s refused (%s)", t->id.c_str(), method.UTF8String, Std(err[@"message"]).c_str());
      return CdpReplyJson(reply, err);
    }
    if (!t->devtools) {
      if (!t->CanQueue()) return reply(OpReply::Error(kCodeBusy, "too many ops before the page exists"));
      std::string copy = *raw;
      t->WhenReady(reply, [this, t, copy, reply] { Cdp(t, {{"m", copy}}, reply); });
      return;
    }
    if (t->devtools.pendingCount >= kPBHMaxPendingCalls) {
      return CdpReplyJson(reply, @{@"code" : @(-32000), @"message" : @"too many calls in flight"});
    }
    t->cdpEvents = true;
    ReplyFn r = reply;
    int mid = [t->devtools send:method
                         params:params
                      sessionId:session
                           then:^(BOOL ok, NSData* json) {
                             r(OpReply::Ok({{"m", std::string(ok ? "{\"result\":" : "{\"error\":") +
                                                       Raw(json.bytes, json.length) + "}"}}));
                           }];
    if (!mid) CdpReplyJson(reply, @{@"code" : @(-32000), @"message" : @"not sent"});
  }

  EventSink* sink_;
  std::map<std::string, std::unique_ptr<Tab>> tabs_;
  std::map<Tab*, std::unique_ptr<Tab>> closing_;  // destroyed, waiting for OnBeforeClose
  NSTimer* poller_ = nil;
  bool quitting_ = false;
};

#pragma mark - Tab implementation

void Tab::Emit(const char* event, const StringMap& data) { mgr->sink()->Emit(event, id, data); }

void Tab::Close() {
  if (closing && !browser) return;
  closing = true;
  for (PendingOp& p : pending)
    if (p.reply) p.reply(OpReply::Error(kCodeUnknownTab, "tab " + id + " closed"));
  pending.clear();
  [cast stop:nil];
  if (browser) browser->GetHost()->CloseBrowser(true);
}

void Tab::OnAfterCreated(CefRefPtr<CefBrowser> b) {
  browser = b;
  NSView* v = (__bridge NSView*)b->GetHost()->GetWindowHandle();
  v.frame = window.contentView.bounds;
  v.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  Log("tab %s: browser created (window %ld, backing %g)", id.c_str(), static_cast<long>(window.windowNumber),
      window.backingScaleFactor);
  if (closing) {
    b->GetHost()->CloseBrowser(true);
    return;
  }
  StartDevTools();
  PollLayer();
  std::vector<PendingOp> ops;
  ops.swap(pending);
  for (PendingOp& p : ops) p.run();
}

// The default (performClose: on the browser's window) does nothing for a borderless window: tear the view down here,
// which finishes the close.
bool Tab::DoClose(CefRefPtr<CefBrowser> b) {
  NSView* v = (__bridge NSView*)b->GetHost()->GetWindowHandle();
  dispatch_async(dispatch_get_main_queue(), ^{
    [v removeFromSuperview];
  });
  return true;
}

void Tab::OnBeforeClose(CefRefPtr<CefBrowser>) {
  Log("tab %s: browser closed", id.c_str());
  [cast stop:nil];
  [devtools close];
  cast = nil;
  devtools = nil;
  browser = nullptr;
  client->DetachObserver();
  [window orderOut:nil];
  [window close];
  window = nil;
  mgr->Closed(this);
}

void Tab::OnTitleChange(CefRefPtr<CefBrowser>, const CefString& title) {
  if (!closing) Emit("title", {{"title", Str(title)}});
}

void Tab::OnAddressChange(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, const CefString& url) {
  if (!closing && frame && frame->IsMain()) Emit("url", {{"url", Str(url)}});
}

void Tab::OnLoadingStateChange(CefRefPtr<CefBrowser>, bool loading, bool back, bool forward) {
  if (closing) return;
  Emit("loading", {{"loading", loading ? "true" : "false"},
                   {"back", back ? "true" : "false"},
                   {"forward", forward ? "true" : "false"}});
}

// The viewer owns the real cursor.
bool Tab::OnCursorChange(CefRefPtr<CefBrowser>, cef_cursor_type_t type) {
  if (!closing) Emit("cursor", {{"type", std::to_string(static_cast<int>(type))}});
  return true;
}

// ⌘-keys the page didn't consume. Editing commands run here (no menu in this background app can target them); the rest
// goes back to the viewer (`key.unhandled`) so its own menus still work while the page is focused.
bool Tab::OnKeyEvent(CefRefPtr<CefBrowser> b, const CefKeyEvent& event, CefEventHandle os) {
  if (event.type != KEYEVENT_RAWKEYDOWN || !(event.modifiers & EVENTFLAG_COMMAND_DOWN)) return false;
  // Pressing ⌘ itself (a flagsChanged event) also arrives as a raw key down with the command flag: only a real keyDown
  // is a shortcut, and only a keyDown may be bounced (the viewer reads its characters).
  NSEvent* ns = (__bridge NSEvent*)os;
  if (!ns || ns.type != NSEventTypeKeyDown) return false;
  CefRefPtr<CefFrame> frame = b->GetFocusedFrame();
  if (!frame) frame = b->GetMainFrame();
  CefRefPtr<CefBrowserHost> host = b->GetHost();
  if (!frame || !host) return false;
  bool shift = event.modifiers & EVENTFLAG_SHIFT_DOWN;
  const char* done = nullptr;
  switch (event.unmodified_character) {
    case 'c': frame->Copy(); done = "copy"; break;
    case 'v': frame->Paste(); done = "paste"; break;
    case 'x': frame->Cut(); done = "cut"; break;
    case 'a': frame->SelectAll(); done = "selectAll"; break;
    case 'z':
      shift ? frame->Redo() : frame->Undo();
      done = shift ? "redo" : "undo";
      break;
    case '=':
    case '+': host->SetZoomLevel(host->GetZoomLevel() + 0.5); done = "zoomIn"; break;
    case '-': host->SetZoomLevel(host->GetZoomLevel() - 0.5); done = "zoomOut"; break;
    case '0': host->SetZoomLevel(0); done = "zoomReset"; break;
    default: break;
  }
  if (done) {
    Log("tab %s: key command %s", id.c_str(), done);
    return true;
  }
  if (NSString* d = CGBase64(ns)) Emit("key.unhandled", {{"d", Std(d)}});
  return true;
}

// Crash recovery is the daemon's (it reloads or recreates the tab); the host only reports.
void Tab::OnRenderProcessTerminated(CefRefPtr<CefBrowser>, cef_termination_status_t status, int code,
                                    const CefString&) {
  if (closing) return;
  const char* s = status == TS_ABNORMAL_TERMINATION ? "abnormal"
                  : status == TS_PROCESS_WAS_KILLED ? "killed"
                  : status == TS_PROCESS_CRASHED    ? "crashed"
                  : status == TS_PROCESS_OOM        ? "oom"
                                                    : "other";
  Emit("tab.crashed", {{"status", s}, {"code", std::to_string(code)}});
}

void Tab::OnNavigationBlocked(CefRefPtr<CefBrowser>, const std::string& url, Verdict v, bool redirect) {
  if (!closing) Emit("nav.blocked", {{"url", url}, {"reason", VerdictReason(v)}, {"redirect", redirect ? "true" : "false"}});
}

void Tab::PollLayer() {
  if (!window || closing) return;
  CALayer* h = FindLayerHost(window.contentView.layer);
  uint32_t ctx = h ? [[h valueForKey:@"contextId"] unsignedIntValue] : 0;
  if (!ctx) return;
  // The window's device pixel ratio (the CALayerHost's own transform scale is meaningless, spike results #2).
  double backing = window.backingScaleFactor;
  if (ctx == lastCtx && backing == lastBacking) return;
  lastCtx = ctx;
  lastBacking = backing;
  Log("tab %s: ctx %u backing %g", id.c_str(), ctx, backing);
  Emit("ctx", {{"id", std::to_string(ctx)}, {"scale", Num(backing)}});
}

void Tab::StartDevTools() {
  if (devtools || !browser) return;
  devtools = [[PBHDevTools alloc] initWithBrowser:browser];
  cast = [[PBHScreencast alloc] initWithDevTools:devtools];
  cast.label = NS(id);
  // The screencast's frames never reach the owner here; other events only once it sent a cdp call on this tab.
  // Weak: the screencast holds the devtools, the devtools hold this block (a strong capture leaked both per tab).
  __weak PBHScreencast* c = cast;
  Tab* tab = this;  // the Tab outlives devtools (closed in OnBeforeClose)
  devtools.onEvent = ^(NSString* method, const void* params, size_t size) {
    if ([method isEqualToString:@"Page.screencastFrame"]) {
      [c frame:[NSData dataWithBytes:params length:size]];
      return;
    }
    if (!tab->cdpEvents || tab->closing || size > kMaxCDPEvent) return;
    tab->Emit("cdp", {{"m", "{\"method\":" + JsonString(Std(method)) + ",\"params\":" + Raw(params, size) + "}"}});
  };
  Log("tab %s: devtools attached (in-process, no debugging port)", id.c_str());
}

// Rebuilds an NSEvent from the viewer's CGEvent bytes and delivers it to Chromium's view the way NSWindow would,
// without going through NSWindow or NSApp sendEvent: (that would try to activate this app on a click).
void Tab::Replay(const StringMap& a, OpReply* r) {
  NSView* web = WebView();
  if (!web) {
    *r = OpReply::Error(kCodeInvalidRequest, "no web view");
    return;
  }
  std::string type = Arg(a, "type") ? *Arg(a, "type") : "event";
  NSArray* calls = nil;
  if (const std::string* c = Arg(a, "calls")) {
    if (c->size() > kMaxCalls * (kMaxCallText + 64)) {
      *r = OpReply::Error(kCodeInvalidRequest, "calls too large");
      return;
    }
    calls = JArr([NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:c->data() length:c->size()]
                                                 options:0
                                                   error:nil]);
    if (!calls) {
      *r = OpReply::Error(kCodeInvalidRequest, "calls must be a JSON array");
      return;
    }
  }
  if (type == "text") {
    // Text input outside a key press (IME candidate picked with the mouse, Press-and-Hold accent menu, dictation).
    if (window.firstResponder != web) [window makeFirstResponder:web];
    ApplyCalls((NSView<NSTextInputClient>*)web, calls);
    PushTextState((NSView<NSTextInputClient>*)web);
    return;
  }
  if (type == "focus") {
    const std::string* on = Arg(a, "on");
    if (!on || (*on != "true" && *on != "false")) {
      *r = OpReply::Error(kCodeInvalidRequest, "focus needs on");
      return;
    }
    bool f = *on == "true";
    window.spoofKey = f;
    if (f) [window makeFirstResponder:web];
    [NSNotificationCenter.defaultCenter
        postNotificationName:f ? NSWindowDidBecomeKeyNotification : NSWindowDidResignKeyNotification
                      object:window];
    browser->GetHost()->SetFocus(f);
    return;
  }
  if (type != "event") {
    *r = OpReply::Error(kCodeInvalidRequest, "type must be event, text or focus");
    return;
  }
  const std::string* b64 = Arg(a, "d");
  double x = 0, y = 0;
  bool hx, hy;
  if (!b64 || b64->size() > kMaxEventB64 || !NumArg(a, "x", &x, &hx) || !NumArg(a, "y", &y, &hy)) {
    *r = OpReply::Error(kCodeInvalidRequest, "event needs d (base64 CGEvent, <= 16 KiB) and numeric x,y");
    return;
  }
  NSData* d = [[NSData alloc] initWithBase64EncodedString:NS(*b64) options:0];
  CGEventRef cg = d ? CGEventCreateFromData(kCFAllocatorDefault, (__bridge CFDataRef)d) : nullptr;
  NSEvent* src = cg ? [NSEvent eventWithCGEvent:cg] : nil;
  if (cg) CFRelease(cg);
  if (!src) {
    *r = OpReply::Error(kCodeInvalidRequest, "d is not a CGEvent");
    return;
  }
  // Pane-local points with a top-left origin; the web view fills the window's content view.
  PBHShadowWindow* win = window;
  NSRect bounds = win.contentView.bounds;
  NSPoint loc = NSMakePoint(x, bounds.size.height - y);
  NSTimeInterval ts = NSProcessInfo.processInfo.systemUptime;
  NSInteger wn = win.windowNumber;
  @try {
    switch (src.type) {
      case NSEventTypeKeyDown:
      case NSEventTypeKeyUp:
      case NSEventTypeFlagsChanged: {
        NSEvent* e;
        if (src.type == NSEventTypeFlagsChanged) {
          e = [NSEvent keyEventWithType:src.type location:NSZeroPoint modifierFlags:src.modifierFlags timestamp:ts
                           windowNumber:wn context:nil characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO
                                keyCode:src.keyCode];
          [web flagsChanged:e];
          break;
        }
        // keyDown/keyUp only from here: characters and ARepeat raise on any other type.
        e = [NSEvent keyEventWithType:src.type location:NSZeroPoint modifierFlags:src.modifierFlags timestamp:ts
                         windowNumber:wn context:nil characters:src.characters ?: @""
          charactersIgnoringModifiers:src.charactersIgnoringModifiers ?: @"" isARepeat:src.ARepeat
                              keyCode:src.keyCode];
        if (!e) break;
        if (win.firstResponder != web) [win makeFirstResponder:web];
        if (src.type == NSEventTypeKeyUp) {
          [web keyUp:e];
        } else if (src.modifierFlags & NSEventModifierFlagCommand) {
          if (![web performKeyEquivalent:e]) [web keyDown:e];
        } else {
          gPendingCalls = calls.count <= kMaxCalls ? calls : nil;
          [web keyDown:e];
          gPendingCalls = nil;
          PushTextState((NSView<NSTextInputClient>*)web);
        }
        break;
      }
      case NSEventTypeLeftMouseDown:
      case NSEventTypeLeftMouseUp:
      case NSEventTypeLeftMouseDragged:
      case NSEventTypeRightMouseDown:
      case NSEventTypeRightMouseUp:
      case NSEventTypeRightMouseDragged:
      case NSEventTypeOtherMouseDown:
      case NSEventTypeOtherMouseUp:
      case NSEventTypeOtherMouseDragged:
      case NSEventTypeMouseMoved:
      case NSEventTypeMouseEntered:
      case NSEventTypeMouseExited: {
        NSEventType et = src.type;
        // eventNumber, clickCount and pressure throw on tracking events (entered/exited): only button events carry
        // them.
        BOOL tracking = et == NSEventTypeMouseEntered || et == NSEventTypeMouseExited;
        BOOL button = !tracking && et != NSEventTypeMouseMoved;
        if (tracking) et = NSEventTypeMouseMoved;
        NSEvent* e = [NSEvent mouseEventWithType:et location:loc modifierFlags:src.modifierFlags timestamp:ts
                                    windowNumber:wn context:nil eventNumber:button ? src.eventNumber : 0
                                      clickCount:button ? src.clickCount : 0 pressure:button ? src.pressure : 0];
        NSView* target = web;
        BOOL down = et == NSEventTypeLeftMouseDown || et == NSEventTypeRightMouseDown || et == NSEventTypeOtherMouseDown;
        if (down) {
          NSView* hit = [win.contentView hitTest:loc];
          mouseTarget = hit ?: web;
          if (win.firstResponder != web) [win makeFirstResponder:web];
        }
        if (et != NSEventTypeMouseMoved && mouseTarget) target = mouseTarget;
        switch (et) {
          case NSEventTypeLeftMouseDown: [target mouseDown:e]; break;
          case NSEventTypeLeftMouseUp: [target mouseUp:e]; break;
          case NSEventTypeLeftMouseDragged: [target mouseDragged:e]; break;
          case NSEventTypeRightMouseDown: [target rightMouseDown:e]; break;
          case NSEventTypeRightMouseUp: [target rightMouseUp:e]; break;
          case NSEventTypeRightMouseDragged: [target rightMouseDragged:e]; break;
          case NSEventTypeOtherMouseDown: [target otherMouseDown:e]; break;
          case NSEventTypeOtherMouseUp: [target otherMouseUp:e]; break;
          case NSEventTypeOtherMouseDragged: [target otherMouseDragged:e]; break;
          default: [web mouseMoved:e]; break;
        }
        break;
      }
      case NSEventTypeScrollWheel:
      case NSEventTypeMagnify:
      case NSEventTypeSmartMagnify:
      case NSEventTypeRotate: {
        PBHEventProxy* p = [PBHEventProxy alloc];
        p.target = src;
        p.win = win;
        p.loc = loc;
        NSEvent* e = (NSEvent*)p;
        if (src.type == NSEventTypeScrollWheel) [web scrollWheel:e];
        else if (src.type == NSEventTypeMagnify) [web magnifyWithEvent:e];
        else if (src.type == NSEventTypeSmartMagnify) [web smartMagnifyWithEvent:e];
        else [web rotateWithEvent:e];
        break;
      }
      default:
        *r = OpReply::Error(kCodeInvalidRequest, "event type " + std::to_string(static_cast<long>(src.type)) +
                                                     " not replayed");
        break;
    }
  } @catch (NSException* e) {
    // Belt and braces: nothing the owner sends may take the host down.
    Log("tab %s: input dropped, %s: %s", id.c_str(), e.name.UTF8String, e.reason.UTF8String ?: "");
    *r = OpReply::Error(kCodeInvalidRequest, "event not replayed");
  }
}

// Tells the viewer where the selection, composition and caret are, so its text input system can answer IME queries
// without a round trip. Caret rect in screen points (it lines up when the tab window sits behind the pane).
void PushTextState(NSView<NSTextInputClient>* web) {
  if (!web || !gManager || ![web respondsToSelector:@selector(selectedRange)] ||
      ![web respondsToSelector:@selector(markedRange)] ||
      ![web respondsToSelector:@selector(firstRectForCharacterRange:actualRange:)])
    return;
  Tab* t = gManager->TabForWindow(web.window);
  if (!t) return;
  NSRange sel = web.selectedRange, marked = web.markedRange;
  NSRect rc = [web firstRectForCharacterRange:sel actualRange:NULL];
  auto rng = [](NSRange x) {
    return std::to_string(x.location == NSNotFound ? -1LL : static_cast<long long>(x.location)) + "," +
           std::to_string(x.length);
  };
  t->Emit("text", {{"sel", rng(sel)},
                   {"marked", rng(marked)},
                   {"rect", Num(rc.origin.x) + "," + Num(rc.origin.y) + "," + Num(rc.size.width) + "," +
                                Num(rc.size.height)}});
}

}  // namespace

std::unique_ptr<TabManager> MakeTabManager(EventSink* sink) { return std::make_unique<TabManagerImpl>(sink); }

}  // namespace pbh
