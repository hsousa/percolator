// Tabs (#322, ported from spike #315 host.mm): pbh::TabManager for real.
//
// One windowed Alloy browser per tab, a child of an invisible borderless PBHShadowWindow (alpha 0, ignores the mouse,
// sharingType none, ordered back only, never key/main, parked off every display without a viewer). What a viewer
// shows is the host's own CAContext holding the IOSurface Chromium displays in our window (page_surface.h): `ctx{id,
// scale}` when the context or the backing scale changes.
//
// Ops (args are strings; numbers as decimal text; booleans "true"/"false"):
//   tab.create{id,url,w,h[,origin][,restore]}  reply {w,h} (adjusted size, points)
//   tab.destroy
//   nav{url[,origin]}  back/forward/reload[{origin}]
//   geometry{w,h[,scale][,x,y][,below]}  integral points, even device pixels; reply {w,h,backing}
//   input{type:key|mouse|scroll,…} (input_policy.h descriptions; key also [calls]; a page tab's phased scroll may
//   swipe back/forward, swipe_nav.h) | input{type:text,calls} | input{type:focus,on}
//   zoom{level}  (Chromium zoom level, 0 = 100 %, |level| <= 10)
//   screencast{on[,maxw,maxh][,bitrate][,label]} | screencast{keyframe:"true"} | screencast{} (stats)
//   cdp{m}  m = {"method":…[,"params":{…}]} -> reply {m: {"result":…} | {"error":…}}
//   viewer{attached}  reply {attached}  (#344: native UI to the viewer; without one the window is parked)
//   answer{id, index|paths|allow}  reply {applied}  (unknown/answered/expired id: applied false)
//   inspector.open{} / inspector.close{}  reply {}  (#415; the surface `<tab>#inspector` then takes geometry, input,
//   viewer, remoteinput and media encode; its events: ctx, cursor, text, key.unhandled, inspector.closed{reason})
//   find{text[,back]}  reply {count, active} once Chromium has counted; the same text again steps to the next match,
//   "" ends the search
//   element{x,y[,hover]} | element{selector[,move][,x,y]}  reply CleanElement's keys (page_element.h, #1643)
//   section{url,state}  Percolator's section in the issue page at `url` (#1707): state = helpers/issue-section JSON; both
//   "" = none. Names of the person's inputs: input/remoteinput `by`.
//   capture{}  reply {type,data}  the view as image/png, or image/jpeg when the PNG is too large (data = base64)
// Events: ctx, title{title}, favicon{url,png} (#398, favicon.h), url{url}, loading{loading,back,forward}, cursor{type}, text{sel,marked,rect},
//   key.unhandled{code,chars,mods}, cdp{m}, nav.blocked{url,reason,redirect}, tab.crashed{status,code},
//   section.click{by,action,issue} (#1707), menu, file, permission, native.cancelled (#344) (+ PageClient's popup, dialog, download.cancelled).
// Ops naming a tab whose browser does not exist yet (CreateBrowser is asynchronous) wait for it, in order.
// Media (#317, HandleMedia): control lines from the media connection drive per-viewer PBHMediaSessions on the tab's
// PBHScreencast (screencast.h: one cast fanned out); records go out through MediaSink (EncodeMediaRecord).
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "args.h"
#include "cdp_policy.h"
#include "favicon.h"
#include "include/cef_browser.h"
#include "include/cef_image.h"
#include "input_policy.h"
#import "cast.h"
#include "host_app.h"
#include "inspector_bridge.h"
#include "inspector_secret.h"
#include "log.h"
#include "page_background.h"
#include "nav_policy.h"
#include "native_ui.h"
#include "page_drag.h"
#include "page_element.h"
#include "section_click.h"
#include "page_find.h"
#include "page_history.h"
#include "page_rules.h"
#include "policy.h"
#include "rate_limiter.h"
#include "remote_input.h"
#include "site_clear.h"
#include "page_sleep.h"
#include "swipe_nav.h"
#import "page_surface.h"
#import "shadow_window.h"
#import "select_hook.h"
#import "window_guard.h"
#include "tab_manager.h"

#pragma mark - Windowed event

// `+[NSEvent eventWithCGEvent:]` of a host-built scroll/magnify CGEvent has no window (measured: the CG window fields don't
// resolve it) and a screen-space location, so Chromium drops it once the tab window is off the screen origin. This
// stand-in answers window/location from the tab window and forwards the rest (phase, momentumPhase, precise deltas).
// Scroll, magnify and middle-button mouse events only: no other event type is wrapped.
@interface PBHWindowedEvent : NSProxy
@property(strong) NSEvent* target;
@property(weak) NSWindow* win;
@property NSPoint loc;
@end
@implementation PBHWindowedEvent
- (NSMethodSignature*)methodSignatureForSelector:(SEL)sel {
  // NSProxy raises on a nil signature, outside any @try: fall back to NSObject's (-description) so an unknown selector
  // is forwarded (and fails inside the caller's @try) instead.
  NSMethodSignature* sig = [_target methodSignatureForSelector:sel];
  return sig ?: [NSObject instanceMethodSignatureForSelector:@selector(description)];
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

namespace pbh {
namespace {

// Monotonic seconds for the per-tab cdp RateLimiter (seam: the limiter itself is tested with a fake clock).
double SteadySeconds() {
  return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
}
double (*gNowSeconds)() = SteadySeconds;
// Runtime.evaluate / callFunctionOn per tab (spec #341 §2): 20 burst, 10/s.
constexpr double kEvalBurst = 20, kEvalPerSecond = 10;
// Input limits (spike): recorded text calls, one call's text.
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

#pragma mark - View finder

// The shown view of class `name` (#374): a back/forward cache restore keeps the page it left as a hidden sibling
// RenderWidgetHostViewCocoa (its own layer, its own renderer), ahead of the shown one in subview order. Measured
// CEF 156: the first match was the hidden page after a back, so input and the ctx went to it (blank viewer, stuck
// scroll). Falls back to the first match when none is shown.
NSView* FindView(NSView* v, NSString* name) {
  NSView* hidden = nil;
  NSMutableArray<NSView*>* stack = [NSMutableArray arrayWithObject:v];
  while (stack.count) {
    NSView* s = stack.lastObject;
    [stack removeLastObject];
    if ([NSStringFromClass(s.class) containsString:name]) {
      if (!s.hiddenOrHasHiddenAncestor) return s;
      if (!hidden) hidden = s;
      continue;
    }
    for (NSView* c in s.subviews.reverseObjectEnumerator) [stack addObject:c];
  }
  return hidden;
}

#pragma mark - Input descriptions -> events

// input_policy.h mods bitmask: shift=1, control=2, option=4, command=8, Caps Lock on=16 (input only: `ModsFrom`, the
// `key.unhandled` mods, leaves Caps Lock out; the viewer's menu matching ignores it).
NSEventModifierFlags Flags(unsigned mods) {
  NSEventModifierFlags f = 0;
  if (mods & 1) f |= NSEventModifierFlagShift;
  if (mods & 2) f |= NSEventModifierFlagControl;
  if (mods & 4) f |= NSEventModifierFlagOption;
  if (mods & 8) f |= NSEventModifierFlagCommand;
  if (mods & 16) f |= NSEventModifierFlagCapsLock;
  return f;
}

unsigned ModsFrom(NSEventModifierFlags f) {
  return ((f & NSEventModifierFlagShift) ? 1u : 0u) | ((f & NSEventModifierFlagControl) ? 2u : 0u) |
         ((f & NSEventModifierFlagOption) ? 4u : 0u) | ((f & NSEventModifierFlagCommand) ? 8u : 0u);
}

// kVK_ANSI_Keypad*: Decimal 41, Multiply 43, Plus 45, Clear 47, Divide 4B, Enter 4C, Minus 4E, Equals 51, 0-7 52-59,
// 8 5B, 9 5C. Not the codes in between (volume 48-4A, F18-F20 4F/50/5A).
bool IsKeypadKeyCode(uint16_t c) {
  return c == 0x41 || c == 0x43 || c == 0x45 || c == 0x47 || c == 0x4B || c == 0x4C || c == 0x4E || (c >= 0x51 && c <= 0x59) ||
         c == 0x5B || c == 0x5C;
}

// AppKit also flags function/navigation keys (Function) and keypad + arrow keys (NumericPad) itself.
NSEventModifierFlags KeyFlags(unsigned mods, uint16_t code) {
  NSEventModifierFlags f = Flags(mods);
  if (IsFunctionKeyCode(code)) f |= NSEventModifierFlagFunction;
  if (IsKeypadKeyCode(code) || (code >= 0x7B && code <= 0x7E)) f |= NSEventModifierFlagNumericPad;
  return f;
}

NSEventType MouseType(MousePhase p, MouseButton b) {
  switch (p) {
    case MousePhase::Down:
      return b == MouseButton::Left ? NSEventTypeLeftMouseDown
             : b == MouseButton::Right ? NSEventTypeRightMouseDown : NSEventTypeOtherMouseDown;
    case MousePhase::Up:
      return b == MouseButton::Left ? NSEventTypeLeftMouseUp
             : b == MouseButton::Right ? NSEventTypeRightMouseUp : NSEventTypeOtherMouseUp;
    case MousePhase::Drag:
      return b == MouseButton::Left ? NSEventTypeLeftMouseDragged
             : b == MouseButton::Right ? NSEventTypeRightMouseDragged : NSEventTypeOtherMouseDragged;
    case MousePhase::Move: break;
  }
  return NSEventTypeMouseMoved;
}

CGEventFlags CgFlags(unsigned mods) {
  CGEventFlags flags = 0;
  if (mods & 1) flags |= kCGEventFlagMaskShift;
  if (mods & 2) flags |= kCGEventFlagMaskControl;
  if (mods & 4) flags |= kCGEventFlagMaskAlternate;
  if (mods & 8) flags |= kCGEventFlagMaskCommand;
  return flags;
}

// AppKit has no public scroll-wheel NSEvent constructor: build the CGEvent here from the description (never bytes from
// the socket), let AppKit wrap it, then give it the tab window (PBHWindowedEvent). dx/dy = NSEvent scrollingDeltaX/Y
// (lines, or points when precise).
NSEvent* ScrollEvent(const ScrollDesc& d, NSWindow* win, NSPoint loc) {
  CGScrollEventUnit unit = d.precise ? kCGScrollEventUnitPixel : kCGScrollEventUnitLine;
  CGEventRef cg = CGEventCreateScrollWheelEvent2(nullptr, unit, 2, static_cast<int32_t>(std::lround(d.dy)),
                                                 static_cast<int32_t>(std::lround(d.dx)), 0);
  if (!cg) return nil;
  // CGEventCreateScrollWheelEvent2 leaves the timestamp 0: no velocity for Chromium = no fling bounce (ns on CLOCK_UPTIME_RAW).
  CGEventSetTimestamp(cg, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
  CGEventSetIntegerValueField(cg, kCGScrollWheelEventIsContinuous, d.precise ? 1 : 0);
  CGEventSetDoubleValueField(cg, kCGScrollWheelEventFixedPtDeltaAxis1, d.dy);
  CGEventSetDoubleValueField(cg, kCGScrollWheelEventFixedPtDeltaAxis2, d.dx);
  if (d.precise) {
    CGEventSetIntegerValueField(cg, kCGScrollWheelEventPointDeltaAxis1, std::lround(d.dy));
    CGEventSetIntegerValueField(cg, kCGScrollWheelEventPointDeltaAxis2, std::lround(d.dx));
  }
  int64_t phase = 0;
  switch (d.phase) {
    case ScrollPhase::None: phase = 0; break;
    case ScrollPhase::Begin: phase = kCGScrollPhaseBegan; break;
    case ScrollPhase::Change: phase = kCGScrollPhaseChanged; break;
    case ScrollPhase::End: phase = kCGScrollPhaseEnded; break;
    case ScrollPhase::Cancel: phase = kCGScrollPhaseCancelled; break;
  }
  int64_t momentum = 0;
  switch (d.momentum) {
    case ScrollMomentum::None: momentum = kCGMomentumScrollPhaseNone; break;
    case ScrollMomentum::Begin: momentum = kCGMomentumScrollPhaseBegin; break;
    case ScrollMomentum::Change: momentum = kCGMomentumScrollPhaseContinue; break;
    case ScrollMomentum::End: momentum = kCGMomentumScrollPhaseEnd; break;
  }
  CGEventSetIntegerValueField(cg, kCGScrollWheelEventScrollPhase, phase);
  CGEventSetIntegerValueField(cg, kCGScrollWheelEventMomentumPhase, momentum);
  CGEventSetFlags(cg, CgFlags(d.mods));
  // Global display coordinates (top-left of the primary screen) of the pane point.
  NSPoint screen = [win convertPointToScreen:loc];
  CGFloat top = NSScreen.screens.firstObject ? NSMaxY(NSScreen.screens.firstObject.frame) : 0;
  CGEventSetLocation(cg, CGPointMake(screen.x, top - screen.y));
  NSEvent* e = [NSEvent eventWithCGEvent:cg];
  CFRelease(cg);
  if (!e) return nil;
  PBHWindowedEvent* p = [PBHWindowedEvent alloc];
  p.target = e;
  p.win = win;
  p.loc = loc;
  return (NSEvent*)p;
}

// Middle button (#1228): `+mouseEventWithType:` has no button number (0 = Chromium sees no middle click, so a middle-
// clicked link never opened a new tab). Built as a CGEvent with kCGMouseButtonCenter instead, wrapped like scroll.
NSEvent* MiddleMouseEvent(NSEventType type, unsigned mods, int clicks, NSWindow* win, NSPoint loc) {
  CGEventType t = type == NSEventTypeOtherMouseDown ? kCGEventOtherMouseDown
                  : type == NSEventTypeOtherMouseUp ? kCGEventOtherMouseUp : kCGEventOtherMouseDragged;
  NSPoint screen = [win convertPointToScreen:loc];
  CGFloat top = NSScreen.screens.firstObject ? NSMaxY(NSScreen.screens.firstObject.frame) : 0;
  CGEventRef cg = CGEventCreateMouseEvent(nullptr, t, CGPointMake(screen.x, top - screen.y), kCGMouseButtonCenter);
  if (!cg) return nil;
  CGEventSetTimestamp(cg, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
  CGEventSetIntegerValueField(cg, kCGMouseEventClickState, clicks);
  CGEventSetFlags(cg, CgFlags(mods));
  NSEvent* e = [NSEvent eventWithCGEvent:cg];
  CFRelease(cg);
  if (!e) return nil;
  PBHWindowedEvent* p = [PBHWindowedEvent alloc];
  p.target = e;
  p.win = win;
  p.loc = loc;
  return (NSEvent*)p;
}

// Trackpad pinch (#345). AppKit has no magnify NSEvent constructor either: a gesture CGEvent from the description
// (never bytes from the socket) with undocumented fields (spike, spec 2026-11-08 trackpad input): CGS type 29
// (NSEventTypeGesture), 110 = gesture subtype (8 = magnify), 132 = gesture phase as CGGesturePhase (began 1, changed 2,
// ended 4, cancelled 8; AppKit maps them to NSEventPhase 1/4/8/16), 113 = magnification (double). Timestamp as for scroll
// (0 = no timing for Chromium). Caller checks type, phase and magnification on the wrapped event (forwarded to the real
// one): nil or any mismatch = not replayed. Wrapped in PBHWindowedEvent like scroll: bare, magnifyWithEvent: reads the screen-space
// locationInWindow as window space and the zoom anchors at the wrong x once the tab window is off the screen origin.
NSEvent* MagnifyEvent(const MagnifyDesc& d, NSWindow* win, NSPoint loc) {
  CGEventRef cg = CGEventCreate(nullptr);
  if (!cg) return nil;
  CGEventSetType(cg, static_cast<CGEventType>(29));
  CGEventSetTimestamp(cg, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
  int64_t phase = 0;
  switch (d.phase) {
    case MagnifyPhase::Begin: phase = 1; break;
    case MagnifyPhase::Change: phase = 2; break;
    case MagnifyPhase::End: phase = 4; break;
    case MagnifyPhase::Cancel: phase = 8; break;
  }
  CGEventSetIntegerValueField(cg, static_cast<CGEventField>(110), 8);
  CGEventSetIntegerValueField(cg, static_cast<CGEventField>(132), phase);
  CGEventSetDoubleValueField(cg, static_cast<CGEventField>(113), d.magnification);
  CGEventSetFlags(cg, CgFlags(d.mods));
  NSPoint screen = [win convertPointToScreen:loc];
  CGFloat top = NSScreen.screens.firstObject ? NSMaxY(NSScreen.screens.firstObject.frame) : 0;
  CGEventSetLocation(cg, CGPointMake(screen.x, top - screen.y));
  NSEvent* e = [NSEvent eventWithCGEvent:cg];
  CFRelease(cg);
  if (!e) return nil;
  PBHWindowedEvent* p = [PBHWindowedEvent alloc];
  p.target = e;
  p.win = win;
  p.loc = loc;
  return (NSEvent*)p;
}

// NSEventPhase the built magnify event must read back (field 132 mapping check).
NSEventPhase ExpectedPhase(MagnifyPhase p) {
  switch (p) {
    case MagnifyPhase::Begin: return NSEventPhaseBegan;
    case MagnifyPhase::Change: return NSEventPhaseChanged;
    case MagnifyPhase::End: return NSEventPhaseEnded;
    case MagnifyPhase::Cancel: return NSEventPhaseCancelled;
  }
  return NSEventPhaseNone;
}

NSNumber* JNum(id v) { return [v isKindOfClass:NSNumber.class] ? v : nil; }
NSString* JStr(id v) { return [v isKindOfClass:NSString.class] ? v : nil; }
NSDictionary* JDict(id v) { return [v isKindOfClass:NSDictionary.class] ? v : nil; }
NSArray* JArr(id v) { return [v isKindOfClass:NSArray.class] ? v : nil; }

void PushTextState(NSView<NSTextInputClient>* web);

}  // namespace
}  // namespace pbh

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

#pragma mark - Swipe navigation hooks (#374)

// Chromium hands the renderer's answers to a scroll gesture to the web view: -processedGestureScrollEvent:consumed:
// (each gesture scroll ack) and -processedOverscroll: (const ui::DidOverscrollParams&). Both are wrapped (original
// first, then swipe_nav.h via the view's page tab). The params struct is read only when the method's type encoding is
// the one measured (swipe_nav.h Known*Encoding): it spells the struct's field types, so a Chromium change turns swipe
// off (logged) instead of reading a guessed layout.
namespace pbh {
void SwipeAcked(NSView* web, bool consumed);
void SwipeOverscrolled(NSView* web, double acc_x, double acc_y, int behavior_x);
}  // namespace pbh

static IMP gOverscrollImp, gGestureAckImp;

static void SwipeOverscrollHook(id self, SEL sel, const void* params) {
  ((void (*)(id, SEL, const void*))gOverscrollImp)(self, sel, params);
  struct DidOverscrollParams {  // = the measured encoding
    float acc_x, acc_y, latest_x, latest_y, velocity_x, velocity_y, point_x, point_y;
    int32_t behavior_x, behavior_y;
  } p;
  std::memcpy(&p, params, sizeof p);
  pbh::SwipeOverscrolled((NSView*)self, p.acc_x, p.acc_y, p.behavior_x);
}

static void SwipeGestureAckHook(id self, SEL sel, const void* event, BOOL consumed) {
  ((void (*)(id, SEL, const void*, BOOL))gGestureAckImp)(self, sel, event, consumed);
  pbh::SwipeAcked((NSView*)self, consumed);
}

// Per class, permanent, installed on the first lookup of the web view (before any scroll it replays).
static void InstallSwipeHooks(NSView* web) {
  static BOOL done;
  if (done || !web) return;
  done = YES;
  Class c = web.class;
  Method over = class_getInstanceMethod(c, NSSelectorFromString(@"processedOverscroll:"));
  Method ack = class_getInstanceMethod(c, NSSelectorFromString(@"processedGestureScrollEvent:consumed:"));
  const char* over_enc = over ? method_getTypeEncoding(over) : nullptr;
  const char* ack_enc = ack ? method_getTypeEncoding(ack) : nullptr;
  if (!over_enc || !ack_enc || !pbh::KnownOverscrollEncoding(over_enc) || !pbh::KnownGestureAckEncoding(ack_enc)) {
    pbh::Log("swipe navigation off: %s processedOverscroll: %s, processedGestureScrollEvent:consumed: %s",
             NSStringFromClass(c).UTF8String, over_enc ?: "(none)", ack_enc ?: "(none)");
    return;
  }
  gOverscrollImp = method_setImplementation(over, (IMP)SwipeOverscrollHook);
  gGestureAckImp = method_setImplementation(ack, (IMP)SwipeGestureAckHook);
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

// One open native UI request of a tab (#344): what was sent and how to answer or refuse it.
struct NativeRequest {
  NativeKind kind = NativeKind::Menu;
  std::vector<MenuItem> items;  // menus: as sent (answer index -> cmd or popup item)
  FileMode mode = FileMode::Open;
  CefRefPtr<CefRunContextMenuCallback> menu;
  std::string link, linkFrame;  // context menu on a link (#1228): Open Link's URL and the frame it is in
  id selectRunner = nil;  // <select>: the runner; the hook holds the popup until SelectEnd
  CefRefPtr<CefFileDialogCallback> file;
  CefRefPtr<CefPermissionPromptCallback> prompt;
  uint64_t promptID = 0;
  CefRefPtr<CefMediaAccessCallback> media;
  uint32_t mediaBits = 0;
};

// Policy answer (also the `dismiss` answer): menu dismissed / held <select> ended with nothing chosen, chooser
// cancelled, permission dismissed.
void Refuse(NativeRequest& r) {
  switch (r.kind) {
    case NativeKind::Menu:
      if (r.menu) r.menu->Cancel();
      else SelectEnd(r.selectRunner, -1);
      break;
    case NativeKind::File:
      if (r.file) r.file->Cancel();
      break;
    case NativeKind::Permission:
      // Dismissed, not denied: a DENY is stored for the origin (measured CEF 156: no later prompt ever reaches the
      // host), so a policy refusal would block the viewer's own prompt later.
      if (r.prompt) r.prompt->Continue(CEF_PERMISSION_RESULT_DISMISS);
      if (r.media) r.media->Cancel();
      break;
  }
}

bool RunSelectPopup(NSView* view, NSMenu* menu, id runner, NSRect bounds, int selected, double font_size);
void SelectPopupEnded(id runner, HoldExit why);
bool IsHostTabWindow(NSWindow* window);
NSPoint ParkedOriginFor(NSSize size);

// A tab's window: borderless, invisible, unreachable, ordered back only (see docs/internals/browser-host.md Tabs).
PBHShadowWindow* MakeParkedWindow(NSPoint parked, double w, double h) {
  PBHShadowWindow* win = [[PBHShadowWindow alloc] initWithContentRect:NSMakeRect(parked.x, parked.y, w, h)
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
  [win setAccessibilityElement:NO];
  win.collectionBehavior = NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle |
                           NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorCanJoinAllSpaces;
  win.contentView.wantsLayer = YES;
  [win orderBack:nil];
  return win;
}

// Hover lookups of one tab (#1643). Held by the tab and by its running lookup: outlives the tab until that one ends.
struct HoverLookups {
  HoverLane lane;
  uint64_t next = 0;
  std::map<uint64_t, std::pair<ElementLookup, ReplyFn>> open;  // not answered yet
};

struct Tab final : PageObserver {
  TabManagerImpl* mgr = nullptr;
  std::string id;
  CefRefPtr<PageClient> client;
  CefRefPtr<CefBrowser> browser;
  PBHShadowWindow* window = nil;
  PBHPageSurface* surface = nil;  // what a viewer on this Mac hosts
  __weak NSView* surfaceView = nil;  // the page's view it shows
  bool awaitsFrame = false;       // that page crashed: its last picture is not shown again
  uint32_t lastCtx = 0;
  double lastBacking = 0;
  bool closing = false;  // tab.destroy / quit: close as soon as the browser exists
  // #1707: Percolator's section in the page at `sectionURL` (no fragment); both empty = none.
  std::string sectionURL, sectionState;
  uint64_t sectionAsk = 0;  // the newest ShowSection: an older one's answers are dropped
  bool sectionBound = false;
  SectionClicks sectionClicks;
  bool cdpEvents = false;  // the owner sent a cdp call on this tab: forward page events
  std::vector<PendingOp> pending;
  SwipeNavigator swipe;  // #374: page tabs only (an inspector surface never navigates)
  bool swipeShown = false;  // the last `swipe` event named a direction
  // This Tab object, never reused (a destroyed tab's id may name a new tab before a scheduled swipe runs).
  const uint64_t serial = [] {
    static uint64_t next;
    return ++next;
  }();
  __weak NSView* mouseTarget = nil;  // hit view of the last mouse down
  PBHDevTools* devtools = nil;
  PBHScreencast* cast = nil;
  RateLimiter evalLimiter{kEvalBurst, kEvalPerSecond};  // Runtime.evaluate / callFunctionOn (CdpGate)
  std::map<uint64_t, NativeRequest> native;  // #344: open requests by broker id
  // The pane's place (geometry x/y/below) while a viewer is attached; without one the window is parked.
  bool hasViewerOrigin = false;
  NSPoint viewerOrigin = NSZeroPoint;
  NSInteger viewerBelow = 0;
  // #398: the favicon fetch generation. A download callback holds it weakly with the value it started at: a newer
  // candidate list or the tab's end (the pointer goes with the Tab) drops the older answer.
  std::shared_ptr<uint64_t> faviconGen = std::make_shared<uint64_t>(0);
  std::shared_ptr<HoverLookups> hovers = std::make_shared<HoverLookups>();
  // #1666: saved Back/Forward around Chromium's own; `historySent` = the last `history` event.
  PageHistory history;
  StringMap historySent, loadingSent;
  bool loading = false;
  // The drag of this page, run through CDP (page_drag.h); `dragData` = Chromium's Input.DragData of the last one.
  PageDrag drag;
  NSDictionary* dragData = nil;
  bool escapeTaken = false;  // Escape ended a drag: its key up is not the page's either
  FindState find;
  ReplyFn findReply;  // the last `find`, until its count is known
  FindArgs findText;
  uint64_t findAsk = 0;
  std::optional<std::pair<bool, Origin>> queuedStep;  // a Back (else Forward) asked while Chromium's list is pruned
  bool typed = false;      // text was typed into the shown document
  bool everTyped = false;  // into any: a page Back/Forward restores may still hold it
  bool heard = false;      // the shown document became audible
  // #415 inspector. A surface is a Tab too (id `<owner>#inspector`, its own window, browser, DevTools channel, cast),
  // never in tabs_: held by its page tab while open, then in the manager's inspectorsClosing_ until OnBeforeClose.
  bool isInspector = false;
  Tab* owner = nullptr;            // surface: its page tab while open (nullptr once closing)
  std::unique_ptr<Tab> inspector;  // page tab: its open surface
  uint64_t inspectorGen = 0;       // page tab: the bridge generation of `inspector`
  bool surfaceViewer = false;      // surface: a viewer shows it (surfaces have no native UI broker entry)
  bool Viewed();

  // PageObserver
  void OnAfterCreated(CefRefPtr<CefBrowser> b) override;
  bool DoClose(CefRefPtr<CefBrowser> b) override;
  void OnBeforeClose(CefRefPtr<CefBrowser> b) override;
  void OnTitleChange(CefRefPtr<CefBrowser>, const CefString& title) override;
  void OnFaviconURLChange(CefRefPtr<CefBrowser> b, const std::vector<std::string>& urls) override;
  void FaviconDone(const std::string& page, CefRefPtr<CefImage> image);
  void OnAddressChange(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, const CefString& url) override;
  void OnLoadingStateChange(CefRefPtr<CefBrowser>, bool now, bool back, bool forward) override;
  void OnNavigationStarted(const std::string& url) override;
  void OnCommitted(bool restored) override;
  void OnAudible() override { heard = true; }
  void OnFindResult(CefRefPtr<CefBrowser>, int count, int active, bool final) override;
  void DropStep() {
    history.Cancel();
    queuedStep.reset();
  }
  void Typed() { typed = everTyped = true; }
  bool OnCursorChange(CefRefPtr<CefBrowser>, cef_cursor_type_t type) override;
  void OnStatusMessage(CefRefPtr<CefBrowser>, const CefString& value) override;
  bool OnKeyEvent(CefRefPtr<CefBrowser> b, const CefKeyEvent& event, CefEventHandle os) override;
  void OnRenderProcessTerminated(CefRefPtr<CefBrowser>, cef_termination_status_t status, int code,
                                 const CefString& error) override;
  void OnNavigationBlocked(CefRefPtr<CefBrowser>, const std::string& url, Verdict v, bool redirect) override;
  bool RunContextMenu(CefRefPtr<CefBrowser>, CefRefPtr<CefContextMenuParams> params, CefRefPtr<CefMenuModel> model,
                      CefRefPtr<CefRunContextMenuCallback> callback) override;
  bool OnFileDialog(CefRefPtr<CefBrowser>, FileMode mode, const std::string& title, const std::string& default_path,
                    const std::vector<std::string>& filters, const std::vector<std::string>& extensions,
                    CefRefPtr<CefFileDialogCallback> callback) override;
  bool OnPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t prompt_id, const std::string& origin, uint32_t bits,
                          CefRefPtr<CefPermissionPromptCallback> callback) override;
  bool OnMediaAccess(CefRefPtr<CefBrowser>, const std::string& origin, uint32_t bits,
                     CefRefPtr<CefMediaAccessCallback> callback) override;
  void OnPermissionDismissed(CefRefPtr<CefBrowser>, uint64_t prompt_id) override;
  bool RunSelect(NSView* view, NSMenu* menu, ::id runner, NSRect bounds, int selected, double font_size);
  // The hook ended the hold of `runner` (any exit): a request still open for it is dropped + native.cancelled.
  bool ForgetSelect(::id runner);  // ::id: inside Tab the name id is the std::string member
  // Registers + emits; false = policy (no viewer, stacked, a second hold, cap, rate-dropped): the caller refuses with its
  // callback. holds: the request is a <select> the hook will hold (one per host, broker rule).
  bool Offer(NativeKind kind, const char* event, NativeRequest request, const std::function<NativeArgs(uint64_t)>& data,
             bool holds = false);
  void Answer(uint64_t nid, const NativeAnswer* answer);  // nullptr = refuse
  void Cancel(const std::vector<NativePending>& gone, bool notify);
  // #1667 (page_background.h): Chromium takes a hidden page view for a background tab's.
  PageUse Use() const;
  void SetHidden(bool hide);
  void BringBack();
  bool pageHidden = false;
  __weak NSResponder* hiddenFocus = nil;  // AppKit takes the focus from a view it hides
  std::chrono::steady_clock::time_point used = std::chrono::steady_clock::now();
  void Place();  // parked (no viewer) or at the viewer's pane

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
    InstallSwipeHooks(v);
    return v;
  }
  void Close();
  void PollLayer(bool fresh = false);
  void StartDevTools();
  void ShowSection();
  void SectionClicked(const void* params, size_t size);
  void Replay(const StringMap& args, OpReply* r);
  void DragIntercepted(const void* params, size_t size);
  void PumpDrag();
  // Pointer input in CSS px about to go to the page; true = a running drag took it.
  bool DragTakes(DragPhase phase, double x, double y, int modifiers);
  bool EndDrag();
  // Escape during a drag ends it; the page gets neither its down nor its up.
  bool EscapeTakes(bool down);
  void Find(const FindArgs& f, ReplyFn reply);
  void AnswerFind();
  void ScheduleSwipe(SwipeNav nav);
  void SwipeNavigate(SwipeNav nav);
  void SendSwipe();
  void SyncHistory();
  void SendHistory();
  void SendLoading();
  void GoHistory(bool back, Origin origin);
};

#pragma mark - site.clear (#321)

// One `site.clear` run: an internal, parked, never-visible browser (about:blank, Agent origin) whose DevTools
// connection (the host's own path: PBHDevTools, not the socket's CdpGate) clears the site's per-origin storage and its
// cookies. A browser is needed because DevTools messages go through one; CefCookieManager's visitor has no completion
// signal when there are no cookies. It is not a tab: never in tabs_/closing_, not in `stats` tabs. The reply goes out
// only after OnBeforeClose, so the browser is gone when the daemon hears back, on every path (done, timeout, quit).
struct SiteClearJob final : PageObserver, std::enable_shared_from_this<SiteClearJob> {
  TabManagerImpl* mgr = nullptr;
  std::string site;
  ReplyFn reply;  // null once answered
  CefRefPtr<PageClient> client;
  CefRefPtr<CefBrowser> browser;
  PBHShadowWindow* window = nil;
  PBHDevTools* devtools = nil;
  ClearLifecycle life;    // when to close, answer and release (site_clear.h); every path goes through it
  std::string failure;    // ClearFailureMessage when the DevTools work failed
  bool cookiesDone = false, cookiesOk = true, storageDone = false, storageOk = true;
  int storagePending = 0;
  struct Doomed {
    std::string name, domain, path, partitionKey;  // partitionKey = raw JSON ("" none)
  };
  std::vector<Doomed> doomed;
  size_t nextDelete = 0;
  int deletesInFlight = 0;

  void OnAfterCreated(CefRefPtr<CefBrowser> b) override;
  bool DoClose(CefRefPtr<CefBrowser> b) override;
  void OnBeforeClose(CefRefPtr<CefBrowser> b) override;
  void OnRenderProcessTerminated(CefRefPtr<CefBrowser>, cef_termination_status_t, int, const CefString&) override;
  void Run();
  void ClearStorage();
  void ClearCookies();
  void PumpDeletes();
  void Check();
  // Do what the lifecycle decided (close the browser, answer, release the gate and registry, free the job).
  void Apply(const ClearLifecycle::Actions& a);
  OpReply Reply() const;
  void Answer();
};

#pragma mark - Manager

class TabManagerImpl final : public TabManager {
 public:
  TabManagerImpl(EventSink* sink, double native_timeout, MediaSink* media)
      : sink_(sink),
        media_(media),
        broker_(native_timeout),
        bridge_(InspectorBridge::Callbacks{
            .on_message =
                [](const std::string& surface, uint64_t gen, std::string message) {
                  if (gManager) gManager->InspectorMessage(surface, gen, message);
                },
            .on_closed =
                [](const std::string& surface, uint64_t gen, const char*) {
                  if (gManager) gManager->InspectorDisconnected(surface, gen);
                },
        }) {
    gManager = this;
    // Displays added, removed or moved: parked windows must stay off all of them.
    screens_ = [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidChangeScreenParametersNotification
                                                               object:nil
                                                                queue:NSOperationQueue.mainQueue
                                                           usingBlock:^(NSNotification*) {
                                                             for (auto& [id, t] : tabs_) {
                                                               if (!t->Viewed()) t->Place();
                                                               if (t->inspector && !t->inspector->Viewed()) t->inspector->Place();
                                                             }
                                                           }];
  }

  EventSink* sink() { return sink_; }
  NativeUiBroker& broker() { return broker_; }
  Tab* PageTab(const std::string& id) {
    auto it = tabs_.find(id);
    return it == tabs_.end() || it->second->closing ? nullptr : it->second.get();
  }
  // The live tab or inspector surface `id`, if it still is the one numbered `serial`.
  Tab* Live(const std::string& id, uint64_t serial) {
    std::optional<std::string> owner = InspectorOwner(id);
    Tab* t = PageTab(owner ? *owner : id);
    if (t && owner) t = t->inspector.get();
    return t && t->serial == serial ? t : nullptr;
  }
  // The live page tab (never an inspector surface or a closing tab) whose window holds `web`.
  Tab* PageTabFor(NSView* web) {
    NSWindow* w = web.window;
    if (!w) return nullptr;
    for (auto& [key, t] : tabs_) {
      if (t->window == w && !t->closing) return t.get();
    }
    return nullptr;
  }

  // An origin for a w x h window meeting no display (native_ui.h ParkedFrame).
  NSPoint Parked(double w, double h) {
    std::vector<NativeRect> screens;
    for (NSScreen* s in NSScreen.screens) {
      screens.push_back({s.frame.origin.x, s.frame.origin.y, s.frame.size.width, s.frame.size.height});
    }
    NativeRect f = ParkedFrame(screens, w, h);
    return NSMakePoint(f.x, f.y);
  }

  // One timer for the earliest native deadline; expired requests are refused + reported (native.cancelled).
  void ArmNativeTimer() {
    [native_timer_ invalidate];
    native_timer_ = nil;
    double due = broker_.NextDeadline();
    if (due < 0 || quitting_) return;
    native_timer_ = [NSTimer scheduledTimerWithTimeInterval:std::max(0.0, due - gNowSeconds()) + 0.01
                                                    repeats:NO
                                                      block:^(NSTimer*) {
                                                        native_timer_ = nil;
                                                        for (const NativePending& p : broker_.Expire(gNowSeconds())) {
                                                          auto it = tabs_.find(p.tab);
                                                          if (it != tabs_.end()) it->second->Cancel({p}, true);
                                                        }
                                                        ArmNativeTimer();
                                                      }];
  }

  void ForgetSelect(id runner) {
    for (auto& [key, t] : tabs_) {
      if (t->ForgetSelect(runner)) return;
    }
  }

  void Handle(const Request& req, ReplyFn reply) override {
    if (req.op == "tab.create") return Create(req, std::move(reply));
    if (req.op == "site.clear") return SiteClear(req, std::move(reply));  // host-level: no tab
    if (req.tab.empty()) return reply(OpReply::Error(kCodeInvalidRequest, req.op + " needs a tab"));
    const StringMap& a = req.args;
    // #415: an inspector surface id names only the surface's own view/input ops.
    if (std::optional<std::string> owner = InspectorOwner(req.tab)) {
      auto o = tabs_.find(*owner);
      Tab* s = o == tabs_.end() ? nullptr : o->second->inspector.get();
      if (!s) return reply(OpReply::Error(kCodeUnknownTab, "no inspector " + req.tab));
      if (!IsInspectorSurfaceOp(req.op)) {
        return reply(OpReply::Error(kCodeInvalidRequest, req.op + " is not an inspector surface op"));
      }
      if (req.op == "geometry") return Geometry(s, a, std::move(reply));
      if (req.op == "input") return InputOp(s, a, std::move(reply));
      if (req.op == "remoteinput") return RemoteInputOp(s, a, std::move(reply));
      return SurfaceViewer(s, a, std::move(reply));
    }
    auto it = tabs_.find(req.tab);
    if (it == tabs_.end()) return reply(OpReply::Error(kCodeUnknownTab, "no tab " + req.tab));
    Tab* t = it->second.get();
    if (BringsPageBack(req.op)) t->BringBack();
    // #1667: the daemon knows nobody looks at the page. Not a use: never agent control, origin untouched.
    if (req.op == "background") return BackgroundOp(t, a, std::move(reply));
    // #317 remote viewer input: a person's input, so before (and never part of) the agent-control rule below; the tab
    // origin is left as it is.
    if (req.op == "remoteinput") return RemoteInputOp(t, a, std::move(reply));
    // The person's per-tab light/dark override: Emulation.setEmulatedMedia on the tab's own DevTools channel, never
    // `cdp` (that would hand the tab to the agent rules); origin untouched.
    if (req.op == "appearance") return AppearanceOp(t, a, std::move(reply));
    // Page notes (#1643, ADR 0069): the person points at the page. Never agent control, origin untouched.
    if (req.op == "element") return ElementOp(t, a, std::move(reply));
    // #1666: the daemon asks before it puts the tab to sleep.
    if (req.op == "sleep.check") return SleepCheckOp(t, a, std::move(reply));
    if (req.op == "find") return FindOp(t, a, std::move(reply));
    // #1707, ADR 0073: Percolator's own script, in its own world. Never agent control, origin untouched.
    if (req.op == "section") return SectionOp(t, a, std::move(reply));
    if (req.op == "capture") return CaptureOp(t, a, std::move(reply));
    // #415 the person's inspector: never agent control, origin untouched.
    if (req.op == "inspector.open") return InspectorOpen(t, a, std::move(reply));
    if (req.op == "inspector.close") {
      if (!a.empty()) return reply(OpReply::Error(kCodeInvalidRequest, "inspector.close takes no args"));
      CloseInspector(t, nullptr);
      return reply(OpReply::Ok());
    }
    // An agent drives the page over cdp: Agent from now on, whatever the call (refused, malformed, queued).
    if (GivesAgentControl(req.op)) {
      t->client->AgentControl();
      if (t->historySent["origin"] != "agent") t->SendHistory();
    }
    if (req.op == "tab.destroy") {
      Log("tab %s: destroy", t->id.c_str());
      CloseInspector(t, nullptr);
      EndTabMedia(t);
      std::unique_ptr<Tab> owned = std::move(it->second);
      tabs_.erase(it);
      Tab* raw = owned.get();
      closing_[raw] = std::move(owned);
      raw->Cancel(broker_.TabClosed(raw->id), false);
      raw->Close();
      return reply(OpReply::Ok());
    }
    if (req.op == "viewer") return Viewer(t, a, std::move(reply));
    if (req.op == "answer") return AnswerOp(t, a, std::move(reply));
    if (req.op == "nav") return Nav(t, a, std::move(reply));
    if (req.op == "back" || req.op == "forward" || req.op == "reload") return History(t, req.op, a, std::move(reply));
    if (req.op == "geometry") return Geometry(t, a, std::move(reply));
    if (req.op == "input") return InputOp(t, a, std::move(reply));
    if (req.op == "zoom") return Zoom(t, a, std::move(reply));
    if (req.op == "screencast") return Screencast(t, a, std::move(reply));
    if (req.op == "cdp") return Cdp(t, a, std::move(reply));
    reply(OpReply::Error(kCodeUnknownOp, "unknown op " + req.op));
  }

  void CloseAll() override {
    // #415: every inspector first (its surface browser joins the ones the quit waits for), then the listener.
    for (auto& [id, t] : tabs_) CloseInspector(t.get(), nullptr);
    bridge_.CloseAll();
    for (const NativePending& p : broker_.Disconnect()) {
      auto it = tabs_.find(p.tab);
      if (it != tabs_.end()) it->second->Cancel({p}, false);
    }
    // A held <select> must end before any browser closes: the outer message loop only runs again once the hook's
    // nested loop returns (spike: SIGTERM while held left only through the 5 s hard _exit). SelectEndAll only flags the
    // hold (SelectHold::EndAll); the nested loop sees it on its next slice (<= 50 ms) and returns with nothing chosen.
    // Covers a hold whose request is already gone.
    SelectEndAll();
    [native_timer_ invalidate];
    native_timer_ = nil;
    quitting_ = true;
    if (clear_) clear_->Apply(clear_->life.OnShutdown());
    [poller_ invalidate];
    poller_ = nil;
    std::vector<Tab*> all;
    for (auto& [id, t] : tabs_) all.push_back(t.get());
    for (auto& [raw, t] : closing_) all.push_back(raw);
    for (Tab* t : all) EndTabMedia(t);
    for (auto& [id, t] : tabs_) closing_[t.get()] = std::move(t);
    tabs_.clear();
    for (Tab* t : all) t->Close();
  }

  StringMap Stats() override {
    uint64_t blocked = 0;
    for (auto& [id, t] : tabs_) blocked += t->client->blocked_resources();
    // #415: live inspectors, their bridge, and the routers of every page channel.
    size_t inspectors = 0;
    RouterStats rs;
    for (auto& [id, t] : tabs_) {
      if (t->inspector) inspectors++;
      if (!t->devtools) continue;
      RouterStats one = [t->devtools routerStats];
      rs.from_inspector += one.from_inspector;
      rs.to_inspector += one.to_inspector;
      rs.swallowed += one.swallowed;
      rs.refused += one.refused;
      rs.dropped += one.dropped;
      for (auto& [d, n] : one.inspector_domains) rs.inspector_domains[d] += n;
    }
    std::string domains;
    for (auto& [d, n] : rs.inspector_domains) domains += (domains.empty() ? "" : ",") + d + ":" + std::to_string(n);
    InspectorBridge::Stats bs = bridge_.GetStats();
    return {{"tabs", std::to_string(tabs_.size())},
            {"inspectors", std::to_string(inspectors)},
            {"inspectors_closing", std::to_string(inspectorsClosing_.size())},
            {"inspector_listening", bs.listening ? "1" : "0"},
            {"inspector_connected", std::to_string(bs.connected)},
            {"inspector_accepted", std::to_string(bs.accepted)},
            {"inspector_refused", std::to_string(bs.refused)},
            {"inspector_from_frontend", std::to_string(rs.from_inspector)},
            {"inspector_to_frontend", std::to_string(rs.to_inspector)},
            {"inspector_swallowed", std::to_string(rs.swallowed)},
            {"inspector_calls_refused", std::to_string(rs.refused)},
            {"inspector_domains", domains},
            {"devtools_dropped", std::to_string(rs.dropped)},
            {"closing", std::to_string(closing_.size())},
            {"devtools", std::to_string(static_cast<long>(PBHDevTools.liveCount))},
            {"surfaces_hidden", std::to_string(HiddenSurfaces())},
            {"pages_background", std::to_string(std::count_if(tabs_.begin(), tabs_.end(), [](const auto& t) { return t.second->pageHidden; }))},
            {"screencasts", std::to_string(static_cast<long>(PBHScreencast.liveCount))},
            {"media_sessions", std::to_string(static_cast<long>(PBHMediaSession.liveCount))},
            {"resources_blocked", std::to_string(blocked)},
            {"cdp_audited", std::to_string(cdp_audited_)},
            {"cdp_rate_limited", std::to_string(cdp_rate_limited_)},
            {"input_refused", std::to_string(input_refused_)},
            {"native_pending", std::to_string(broker_.pending_count())},
            {"select_hook", SelectHookInstalled() ? "1" : "0"},
            {"select_held", SelectHeld() ? "1" : "0"},
            {"windows_suppressed", std::to_string(WindowsSuppressed())},
            {"site_clear", clearGate_.busy() ? "1" : "0"}};
  }

  // OnBeforeClose: the browser is gone; the Tab is freed on the next turn (its PageClient is still in a callback).
  void Closed(Tab* t) {
    if (t->isInspector) {
      // Normally already closing (CloseInspector); a surface browser that went away on its own is closed now.
      if (t->owner && t->owner->inspector.get() == t) CloseInspector(t->owner, kInspectorClosedGone);
      auto s = inspectorsClosing_.find(t);
      if (s == inspectorsClosing_.end()) return;
      std::shared_ptr<Tab> doomed(std::move(s->second));
      inspectorsClosing_.erase(s);
      dispatch_async(dispatch_get_main_queue(), ^{
        (void)doomed;  // released here (its PageClient is still in a callback)
      });
      return;
    }
    auto it = closing_.find(t);
    if (it == closing_.end()) {
      // Closed without tab.destroy (cannot happen with our clients: Chromium closes only on request). Forget it.
      for (auto i = tabs_.begin(); i != tabs_.end(); ++i) {
        if (i->second.get() == t) {
          EndTabMedia(t);  // still live under its id (a destroyed tab's id may already name a new tab: not there)
          closing_[t] = std::move(i->second);
          tabs_.erase(i);
          break;
        }
      }
      it = closing_.find(t);
      if (it == closing_.end()) return;
    }
    t->Cancel(broker_.TabClosed(t->id), false);
    std::shared_ptr<Tab> doomed(std::move(it->second));
    closing_.erase(it);
    dispatch_async(dispatch_get_main_queue(), ^{
      (void)doomed;  // released here
    });
  }

#pragma mark Media (#317)

  void HandleMedia(const MediaControl& c) override {
    if (quitting_) return;
    if (c.kind == MediaControl::Kind::Encode) return MediaEncode(c);
    if (c.kind == MediaControl::Kind::Stop) {
      std::string tab;
      if (!sids_.End(c.sid, &tab)) {
        Log("media: stop for unknown sid %s ignored", c.sid.c_str());
        return;
      }
      pending_media_.erase(c.sid);
      if (Tab* t = FindTab(tab)) [t->cast removeSession:NS(c.sid)];
      media_->Forget(c.sid);  // retired: this sid never sends again on this connection
      return;
    }
    const std::string* tab = sids_.TabOf(c.sid);
    auto pending = pending_media_.find(c.sid);
    if (tab && pending != pending_media_.end()) {
      // Waiting for its tab's page: rate and hold apply when it starts (it starts with a keyframe anyway).
      if (c.kind == MediaControl::Kind::Rate) {
        pending->second.c.bitrate = c.bitrate;
        pending->second.c.fps = c.fps;
      } else if (c.kind == MediaControl::Kind::Hold) {
        pending->second.held = c.on;
      }
      return;
    }
    Tab* t = tab ? FindTab(*tab) : nullptr;
    NSString* sid = NS(c.sid);
    PBHMediaSession* s = t ? [t->cast sessionNamed:sid] : nil;
    if (!s) {
      Log("media: op for unknown sid %s ignored", c.sid.c_str());
      return;
    }
    switch (c.kind) {
      case MediaControl::Kind::Rate:
        [s setRate:static_cast<int>(c.bitrate) fps:static_cast<int>(c.fps)];
        break;
      case MediaControl::Kind::Keyframe:
        [s requestKeyframe];
        [t->cast encodeLatestFor:sid];  // a still page sends no new frame
        break;
      case MediaControl::Kind::Refresh:
        [s requestRefresh];
        [t->cast encodeLatestFor:sid];
        break;
      case MediaControl::Kind::Ltr: {
        NSMutableArray<NSNumber*>* tokens = [NSMutableArray arrayWithCapacity:c.tokens.size()];
        for (uint64_t v : c.tokens) [tokens addObject:@(v)];
        [s acknowledgeLTR:tokens];
        break;
      }
      case MediaControl::Kind::Hold:
        s.held = c.on;
        if (!c.on && s.dirty) [t->cast encodeLatestFor:sid];  // frames came while held: the latest now
        break;
      case MediaControl::Kind::Encode:
      case MediaControl::Kind::Stop:
        break;
    }
  }

  void MediaLost() override {
    pending_media_.clear();
    std::vector<std::pair<std::string, std::string>> all = sids_.Lost();
    for (const auto& [sid, tab] : all) {
      if (Tab* t = FindTab(tab)) [t->cast removeSession:NS(sid)];
    }
    if (!all.empty()) Log("media: connection lost, %zu sessions ended", all.size());
  }

  // Tab destroyed / closed / crashed / quit: each of its sessions gets an ended record, then goes (cast stops).
  void EndTabMedia(Tab* t) {
    for (const std::string& sid : sids_.EndTab(t->id)) {
      pending_media_.erase(sid);
      [t->cast removeSession:NS(sid)];
      SendEnded(sid, kMediaEndedTabClosed);
    }
  }

  // An encoded frame of a live session -> one record. The session is current (an invalidated one never calls).
  void SendFrame(const std::string& sid, NSData* avcc, const PBHFrameInfo& info) {
    MediaRecord r;
    r.sid = sid;
    r.flags = static_cast<uint8_t>((info.keyframe ? kMediaKeyframe : 0) | (info.refresh ? kMediaRefresh : 0) | (info.hevc ? kMediaHevc : 0));
    r.pts_us = info.ptsMicros;
    r.w = static_cast<uint16_t>(std::clamp(info.width, 0, 65535));
    r.h = static_cast<uint16_t>(std::clamp(info.height, 0, 65535));
    r.ltr = info.ltr;
    PBHMediaSession* s = SessionFor(sid);
    if (s.stills) {
      r.flags |= kMediaContent;
      r.content = info.content;
    }
    std::optional<std::string> rec =
        EncodeMediaRecord(r, std::string_view(static_cast<const char*>(avcc.bytes), avcc.length));
    if (!rec) {
      Log("media: %s frame of %lu bytes over the record limit dropped", sid.c_str(), static_cast<unsigned long>(avcc.length));
      // A keyframe asked again would be as big: a keyframe over the limit halves the session's pixel budget (the
      // encoder restarts smaller, as a keyframe); a P frame asks a keyframe.
      if (info.keyframe) {
        s.maxPixels = static_cast<int>(ShrunkMediaBudget(info.width, info.height));
      } else {
        [s requestKeyframe];
      }
      return;
    }
    if (media_->Send(sid, std::move(*rec), info.keyframe) == MediaSink::Result::Lost) [s requestKeyframe];
  }

  // A settled page's lossless picture (#1521) -> one still record. Dropped when the viewer is behind: never asked again.
  void SendStill(const std::string& sid, NSData* png, int w, int h, uint32_t content) {
    MediaRecord r;
    r.sid = sid;
    r.flags = kMediaStill | kMediaContent;
    r.w = static_cast<uint16_t>(w);
    r.h = static_cast<uint16_t>(h);
    r.content = content;
    std::optional<std::string> rec = EncodeMediaRecord(r, std::string_view(static_cast<const char*>(png.bytes), png.length));
    if (!rec || media_->Send(sid, std::move(*rec), false) != MediaSink::Result::Queued) {
      Log("media: %s still of %lu bytes dropped", sid.c_str(), static_cast<unsigned long>(png.length));
    }
  }

 private:
  struct PendingMedia {
    MediaControl c;
    bool held = false;
    uint64_t gen = 0;
  };

  // A live tab, or a live inspector surface by its surface id (#415: media sessions address surfaces this way).
  Tab* FindTab(const std::string& id) {
    if (std::optional<std::string> owner = InspectorOwner(id)) {
      auto o = tabs_.find(*owner);
      return o == tabs_.end() ? nullptr : o->second->inspector.get();
    }
    auto it = tabs_.find(id);
    return it == tabs_.end() ? nullptr : it->second.get();
  }

  PBHMediaSession* SessionFor(const std::string& sid) {
    const std::string* tab = sids_.TabOf(sid);
    Tab* t = tab ? FindTab(*tab) : nullptr;
    return t ? [t->cast sessionNamed:NS(sid)] : nil;
  }

  void SendEnded(const std::string& sid, const std::string& why) {
    MediaRecord r;
    r.sid = sid;
    r.flags = kMediaEnded;
    std::optional<std::string> rec = EncodeMediaRecord(r, why);
    // keyframe: admitted on a lost sid too (the daemon must learn the session ended).
    if (rec && media_->Send(sid, std::move(*rec), true) != MediaSink::Result::Queued) {
      Log("media: ended record for %s (%s) not queued", sid.c_str(), why.c_str());
    }
    Log("media: session %s ended (%s)", sid.c_str(), why.c_str());
  }

  void MediaEncode(const MediaControl& c) {
    std::string old;
    uint64_t gen = 0;
    MediaSids::Verdict verdict = sids_.Encode(c.sid, c.tab, &old, &gen);
    switch (verdict) {
      case MediaSids::Verdict::Retired:
        Log("media: encode reuses retired sid %s, refused", c.sid.c_str());
        SendEnded(c.sid, kCodeInvalidRequest);
        return;
      case MediaSids::Verdict::Full:
        Log("media: encode %s past %zu sids on this connection, refused", c.sid.c_str(), kMaxMediaSids);
        SendEnded(c.sid, kCodeInvalidRequest);
        return;
      case MediaSids::Verdict::TooMany: {
        Log("media: encode %s past %zu sessions per tab / %zu in all, refused", c.sid.c_str(), kMaxMediaSessionsPerTab,
            kMaxMediaSessions);
        // A live sid that would move onto a full tab: its old session ends too (the daemon learns one ending).
        std::string ignored;
        if (!old.empty() && sids_.End(c.sid, &ignored)) {
          pending_media_.erase(c.sid);
          if (Tab* o = FindTab(old)) [o->cast removeSession:NS(c.sid)];
        }
        SendEnded(c.sid, kCodeInvalidRequest);
        return;
      }
      case MediaSids::Verdict::Replace:
      case MediaSids::Verdict::Create:
        break;
    }
    Tab* t = FindTab(c.tab);
    if (t) t->BringBack();
    if (verdict == MediaSids::Verdict::Replace) {
      // Replace = same stream (not forgotten). On the same live tab addSession swaps the session in place (the cast
      // keeps running, its cached frame feeds the new one); otherwise the old session goes first.
      pending_media_.erase(c.sid);
      bool in_place = old == c.tab && t && !t->closing && t->cast;
      if (!in_place) {
        if (Tab* o = FindTab(old)) [o->cast removeSession:NS(c.sid)];
      }
      Log("media: encode replaces session %s%s", c.sid.c_str(), in_place ? " in place" : "");
    }
    std::string ignored;
    if (!t || t->closing) {
      sids_.End(c.sid, &ignored);
      SendEnded(c.sid, kCodeUnknownTab);
      return;
    }
    if (t->cast) return StartSession(t, c, false, gen);
    if (!t->CanQueue()) {
      sids_.End(c.sid, &ignored);
      SendEnded(c.sid, kCodeInvalidRequest);
      return;
    }
    pending_media_[c.sid] = PendingMedia{c, false, gen};
    std::string sid = c.sid;
    // Tab::Close drops pending ops without running them; EndTabMedia ends this sid then.
    t->WhenReady(nullptr, [this, t, sid, gen] {
      auto p = pending_media_.find(sid);
      if (p == pending_media_.end() || p->second.gen != gen || !sids_.Current(sid, gen)) return;
      PendingMedia pm = p->second;
      pending_media_.erase(p);
      StartSession(t, pm.c, pm.held, gen);
    });
  }

  // The session's encoder failed kPBHMaxEncoderStartFailures starts in a row: it ends (`encoderFailed`, retired).
  void MediaEncoderFailed(const std::string& sid, uint64_t gen) {
    std::string tab;
    if (!sids_.Current(sid, gen) || !sids_.End(sid, &tab)) return;
    if (Tab* t = FindTab(tab)) [t->cast removeSession:NS(sid)];
    SendEnded(sid, kMediaEndedEncoderFailed);
  }

  void StartSession(Tab* t, const MediaControl& c, bool held, uint64_t gen) {
    std::string sid = c.sid;
    PBHMediaSession* s = [[PBHMediaSession alloc] initWithSid:NS(sid)
                                                      bitrate:static_cast<int>(c.bitrate)
                                                          fps:static_cast<int>(c.fps)
                                                    maxPixels:static_cast<int>(c.max_pixels)
                                                       output:^(NSString*, NSData* avcc, PBHFrameInfo info) {
                                                         if (gManager) gManager->SendFrame(sid, avcc, info);
                                                       }];
    s.held = held;
    s.stills = c.stills;
    s.fullColour = c.full_colour;
    s.onFailed = ^{
      if (gManager) gManager->MediaEncoderFailed(sid, gen);
    };
    [t->cast addSession:s];
    Log("tab %s: media session %s (%.0f bit/s, %.0f fps, %.0f px)", t->id.c_str(), sid.c_str(), c.bitrate, c.fps,
        c.max_pixels);
  }

 public:
  void EnsurePoller() {
    if (poller_ || quitting_) return;
    poller_ = [NSTimer scheduledTimerWithTimeInterval:1.0 / 30
                                              repeats:YES
                                                block:^(NSTimer*) {
                                                  for (auto& [id, t] : tabs_) {
                                                    t->PollLayer();
                                                    if (t->inspector) t->inspector->PollLayer();
                                                  }
                                                }];
  }

  // Tabs whose viewer sees another page than the one shown (one kept for Back/Forward).
  size_t HiddenSurfaces() {
    size_t n = 0;
    for (auto& [id, t] : tabs_) {
      if (t->pageHidden) continue;
      CALayer* shown = FindView(t->window.contentView, @"RenderWidgetHostViewCocoa").layer;
      CALayer* l = t->surface.source;
      while (l && l != shown) l = l.superlayer;
      if (t->surface && !l) n++;
    }
    return n;
  }

  // Chromium changed a page's surface (page_surface.h).
  void SurfaceShown(CALayer* layer) {
    if (NSWindow* w = WindowOfLayer(layer)) {
      Tab* t = TabForWindow(w);
      // Not a page kept for Back/Forward in the same window.
      if (t && FindSurfaceLayer(FindView(w.contentView, @"RenderWidgetHostViewCocoa").layer) == layer) t->PollLayer(true);
      return;
    }
    // A new layer gets its surface before its place: look again once it has one.
    dispatch_async(dispatch_get_main_queue(), ^{
      if (NSWindow* w = WindowOfLayer(layer); w && gManager) gManager->SurfaceShown(layer);
    });
  }

  // A live tab or inspector surface by its window.
  Tab* TabForWindow(NSWindow* w) {
    for (auto& [id, t] : tabs_) {
      if (t->window == w) return t.get();
      if (t->inspector && t->inspector->window == w) return t->inspector.get();
    }
    return nullptr;
  }

#pragma mark Inspector (#415)

  // inspector.open{} (person path): at most one surface per tab (open again = ok, same surface). The surface loads the
  // bundled frontend pointed at the bridge path for this surface; the page's DevTools channel starts routing for it.
  void InspectorOpen(Tab* t, const StringMap& a, ReplyFn reply) {
    if (!a.empty()) return reply(OpReply::Error(kCodeInvalidRequest, "inspector.open takes no args"));
    if (quitting_) return reply(OpReply::Error(kCodeShuttingDown, "host is quitting"));
    if (t->inspector) return reply(OpReply::Ok());
    if (t->closing || !t->browser || !t->devtools || !t->window) {
      return reply(OpReply::Error(kCodeInvalidRequest, "tab has no page yet"));
    }
    if (TabLimitReached(LiveInspectors(), inspectorsClosing_.size())) {  // counted apart from the tabs
      return reply(OpReply::Error(kCodeTabLimit, "at most " + std::to_string(kMaxTabs) + " inspectors"));
    }
    InstallGuards();
    std::string surface = InspectorSurfaceId(t->id);
    std::optional<InspectorBridge::Ticket> ticket = bridge_.Open(surface);
    if (!ticket) return reply(OpReply::Error(kCodeInvalidRequest, "inspector listener failed"));
    NSSize size = t->window.contentView.bounds.size;
    double w = size.width, h = size.height;
    auto s = std::make_unique<Tab>();
    s->mgr = this;
    s->id = surface;
    s->isInspector = true;
    s->owner = t;
    s->window = MakeParkedWindow(Parked(w, h), w, h);
    s->client = new PageClient(surface, Origin::Person, sink_, s.get());
    s->client->SetInspectorSurface();
    CefWindowInfo info;
    info.SetAsChild((__bridge CefWindowHandle)s->window.contentView, CefRect(0, 0, static_cast<int>(w), static_cast<int>(h)));
    info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
    CefBrowserSettings bs;
    // The URL holds the secret: never logged.
    if (!CefBrowserHost::CreateBrowser(info, s->client, InspectorFrontendUrl(ticket->port, ticket->path), bs, nullptr,
                                       nullptr)) {
      s->client->DetachObserver();
      [s->window orderOut:nil];
      bridge_.Close(surface);
      return reply(OpReply::Error(kCodeInvalidRequest, "CreateBrowser failed"));
    }
    BrowserRegistry::Added();  // until OnBeforeClose: a quit waits for the surface too
    t->inspectorGen = ticket->gen;
    InspectorBridge* bridge = &bridge_;
    [t->devtools openInspector:[bridge, surface](std::string m) { bridge->Send(surface, std::move(m)); }];
    t->inspector = std::move(s);
    EnsurePoller();
    Log("tab %s: inspector open (%.0fx%.0f)", t->id.c_str(), w, h);
    reply(OpReply::Ok());
  }

  // Ends t's inspector (no-op without one): bridge secret + connection, the router's close plan on the page channel,
  // the surface's media sessions (ended tabClosed), then its browser. reason: emit inspector.closed{reason}.
  void CloseInspector(Tab* t, const char* reason) {
    if (!t || !t->inspector) return;
    std::unique_ptr<Tab> s = std::move(t->inspector);
    t->inspectorGen = 0;
    bridge_.Close(s->id);
    [t->devtools closeInspector];
    if (!t->sectionState.empty()) t->ShowSection();  // the plan's Runtime.disable took its binding
    EndTabMedia(s.get());
    s->owner = nullptr;
    Log("tab %s: inspector closed (%s)", t->id.c_str(), reason ? reason : "requested");
    if (reason) s->Emit(kEventInspectorClosed, {{"reason", reason}});
    Tab* raw = s.get();
    inspectorsClosing_[raw] = std::move(s);
    raw->Close();
  }

  // Bridge callbacks (main queue). A gen other than the tab's current one is a closed or reopened inspector's.
  void InspectorMessage(const std::string& surface, uint64_t gen, const std::string& message) {
    if (Tab* t = InspectorOwnerTab(surface, gen)) [t->devtools fromInspector:message];
  }
  void InspectorDisconnected(const std::string& surface, uint64_t gen) {
    if (Tab* t = InspectorOwnerTab(surface, gen)) CloseInspector(t, kInspectorClosedDisconnected);
  }

 private:
  size_t LiveInspectors() const {
    size_t n = 0;
    for (auto& [id, t] : tabs_) n += t->inspector ? 1 : 0;
    return n;
  }

  Tab* InspectorOwnerTab(const std::string& surface, uint64_t gen) {
    std::optional<std::string> owner = InspectorOwner(surface);
    auto it = owner ? tabs_.find(*owner) : tabs_.end();
    if (it == tabs_.end()) return nullptr;
    Tab* t = it->second.get();
    return t->inspector && t->inspectorGen == gen ? t : nullptr;
  }

  // Takes the input's name out of `args` and tells the section's click check about it, before the page can answer.
  static bool NoteInput(Tab* t, ArgMap& args, const std::function<SectionInput()>& describe) {
    std::string by;
    if (!TakeInputName(args, &by)) return false;
    if (!t->sectionURL.empty()) t->sectionClicks.Input(describe(), by, gNowSeconds());
    return true;
  }

  static SectionInput LocalInput(Tab* t, const ArgMap& args) {
    using K = SectionInput::Kind;
    const std::string* type = Arg(args, "type");
    if (!type || *type == "scroll" || *type == "focus") return {K::Hover};
    NSSize size = t->window.contentView.bounds.size;
    if (*type == "mouse") {
      std::optional<MouseDesc> m = ParseMouse(args, size.width, size.height);
      if (!m) return {};
      if (m->phase == MousePhase::Move) return {K::Hover};
      if (m->phase == MousePhase::Down) return {K::MouseDown};
      if (m->phase != MousePhase::Up || m->button != MouseButton::Left) return {};
      return {K::LeftUp, m->x / size.width, m->y / size.height};
    }
    std::optional<KeyDesc> k = *type == "key" ? ParseKey(args) : std::nullopt;
    if (!k) return {};
    if (k->code == 48) return {K::Tab};
    if (k->code == 36 || k->code == 76 || k->code == 49) return {k->down ? K::PressDown : K::PressUp};  // Return, Enter, Space
    return {};
  }

  static SectionInput RemoteInput(const ArgMap& args) {
    using K = SectionInput::Kind;
    // Fractions of the pane, as sent: a pane of 1 x 1.
    std::optional<RemoteInputDesc> d = ParseRemoteInput(args, 1, 1, 0);
    if (!d) return {};
    using R = RemoteInputDesc::Kind;
    if (d->kind == R::Wheel || d->kind == R::Copy) return {K::Hover};
    if (d->kind == R::Mouse) {
      if (d->type == "mouseMoved") return {d->button == "none" ? K::Hover : K::Other};
      if (d->type == "mousePressed") return {K::MouseDown};
      return d->button == "left" ? SectionInput{K::LeftUp, d->x, d->y} : SectionInput{};
    }
    if (d->kind != R::Key) return {};
    if (d->vk == 9) return {K::Tab};
    if (d->vk == 13 || d->vk == 32) return {d->type == "keyUp" ? K::PressUp : K::PressDown};
    return {};
  }

  void InputOp(Tab* t, const StringMap& given, ReplyFn reply) {
    StringMap a = given;
    if (!NoteInput(t, a, [&] { return LocalInput(t, a); })) {
      input_refused_++;
      return reply(OpReply::Error(kCodeInvalidRequest, "malformed input name"));
    }
    OpReply r = OpReply::Ok();
    if (t->browser) t->Replay(a, &r);
    else r = OpReply::Error(kCodeInvalidRequest, "tab has no page yet");
    if (!r.ok && r.code == kCodeInvalidRequest) input_refused_++;
    reply(r);
  }

  // viewer{attached} on a surface: placement only (an inspector surface's native UI is always policy).
  void SurfaceViewer(Tab* s, const StringMap& a, ReplyFn reply) {
    std::optional<bool> on = ViewerArg(a);
    if (!on) return reply(OpReply::Error(kCodeInvalidRequest, "viewer needs attached (true|false)"));
    s->surfaceViewer = *on;
    if (!*on) s->EndDrag();
    s->Place();
    reply(OpReply::Ok({{"attached", *on ? "true" : "false"}}));
  }

  void InstallGuards() {
    static bool hooked = InstallSelectHook(&RunSelectPopup, &SelectPopupEnded, broker_.timeout() + kHoldGrace);
    (void)hooked;
    static bool shown = InstallSurfaceHook([](CALayer* layer) {
      if (gManager) gManager->SurfaceShown(layer);
    });
    (void)shown;
    static bool guarded = InstallWindowGuard(&IsHostTabWindow, &ParkedOriginFor);
    (void)guarded;
  }

 public:
  // OnBeforeClose of the site.clear browser: the gate opens, the job is freed next turn (its client is in a callback).
  // The job's gate is released (answered, registry given back): a new site.clear may start. The job object stays alive
  // while its browser may still call it (created late or closing): `lingering_` until ClearForgotten.
  void ClearReleased(SiteClearJob* job) {
    clearGate_.End();
    if (clear_.get() != job) return;
    std::shared_ptr<SiteClearJob> j = std::move(clear_);
    clear_.reset();
    if (job->life.closed()) {
      dispatch_async(dispatch_get_main_queue(), ^{
        (void)j;
      });
    } else {
      lingering_.push_back(std::move(j));
    }
  }

  // OnBeforeClose of the job's browser: free it (next turn: its client is in a callback).
  void ClearForgotten(SiteClearJob* job) {
    std::shared_ptr<SiteClearJob> doomed;
    for (auto it = lingering_.begin(); it != lingering_.end(); ++it) {
      if (it->get() != job) continue;
      doomed = std::move(*it);
      lingering_.erase(it);
      break;
    }
    if (!doomed && clear_.get() == job) {
      doomed = std::move(clear_);
      clear_.reset();
    }
    if (doomed) {
      dispatch_async(dispatch_get_main_queue(), ^{
        (void)doomed;
      });
    }
  }

 private:
  // site.clear{site} (#321): the person's "clear this site's data". Only the daemon's authenticated socket reaches it,
  // and the daemon sends it only for a person-originated request; the agent `cdp` allowlist is unchanged.
  void SiteClear(const Request& req, ReplyFn reply) {
    std::optional<std::string> site = SiteArg(req.args);
    if (!site) return reply(OpReply::Error(kCodeInvalidRequest, "site.clear needs exactly a canonical `site`"));
    if (quitting_) return reply(OpReply::Error(kCodeShuttingDown, "host is quitting"));
    if (!clearGate_.TryBegin()) return reply(OpReply::Error(kCodeInvalidRequest, "busy"));
    InstallGuards();
    auto job = std::make_shared<SiteClearJob>();
    job->mgr = this;
    job->site = *site;
    job->reply = std::move(reply);
    NSPoint parked = Parked(100, 100);
    job->window = MakeParkedWindow(parked, 100, 100);
    job->client = new PageClient("site.clear", Origin::Agent, sink_, job.get());
    job->client->AllowInitialBlank();
    CefWindowInfo info;
    info.SetAsChild((__bridge CefWindowHandle)job->window.contentView, CefRect(0, 0, 100, 100));
    info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
    CefBrowserSettings bs;
    Log("site.clear: start (%zu byte site)", site->size());
    if (!CefBrowserHost::CreateBrowser(info, job->client, "about:blank", bs, nullptr, nullptr)) {
      job->client->DetachObserver();
      [job->window orderOut:nil];
      clearGate_.End();  // never counted in the registry
      return job->reply(OpReply::Error(kCodeInvalidRequest, "CreateBrowser failed"));
    }
    BrowserRegistry::Added();  // until OnBeforeClose, like a tab's browser
    clear_ = job;
    std::weak_ptr<SiteClearJob> weak = job;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(kSiteClearTimeoutSeconds * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                     if (std::shared_ptr<SiteClearJob> j = weak.lock()) j->Apply(j->life.OnTimeout());
                   });
    // Hard backstop: a browser that never reports closed (or never appears) must not hold the gate and the registry.
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>((kSiteClearTimeoutSeconds + kSiteClearBackstopSeconds) * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
          if (std::shared_ptr<SiteClearJob> j = weak.lock()) j->Apply(j->life.OnBackstop());
        });
  }

  void Create(const Request& req, ReplyFn reply) {
    InstallGuards();
    const StringMap& a = req.args;
    std::string id = Arg(a, "id") ? *Arg(a, "id") : req.tab;
    if (id.empty()) return reply(OpReply::Error(kCodeInvalidRequest, "tab.create needs an id"));
    // '#' is the inspector surface marker (#415, inspector_secret.h): never in a tab id.
    if (!IsValidTabId(id)) return reply(OpReply::Error(kCodeInvalidRequest, "tab ids never contain '#'"));
    if (tabs_.count(id)) return reply(OpReply::Error(kCodeTabExists, "tab " + id + " already exists"));
    if (TabLimitReached(tabs_.size(), closing_.size())) {  // closing tabs still hold a browser
      return reply(OpReply::Error(kCodeTabLimit, "at most " + std::to_string(kMaxTabs) + " tabs"));
    }
    Origin origin;
    if (!OriginArg(a, Origin::Person, &origin)) return reply(OpReply::Error(kCodeInvalidRequest, "bad origin"));
    std::optional<TabSize> size = CreateSizeArgs(a);
    if (!size) return reply(OpReply::Error(kCodeInvalidRequest, "w/h must be 1...16384"));
    double w = size->w, h = size->h;
    std::string url = Arg(a, "url") ? *Arg(a, "url") : "";
    const bool restore = Arg(a, "restore") != nullptr;
    if (url.empty()) {
      url = "about:blank";  // the host's own blank page: not a navigation anyone asked for
    } else if (Verdict v = CheckNavigation(url, origin, NavEntry::Nav, restore ? "" : PrivateHostKey(url));
               v != Verdict::Allow) {
      // The daemon authorized the address it asks for: its own private host is allowed (ADR 0024). A `restore` replay
      // after a restart carries no authorization.
      Log("tab %s: create refused (%s)", id.c_str(), VerdictReason(v));
      return reply(OpReply::Error(kCodeBlocked, VerdictReason(v)));
    }
    double scale = NSScreen.mainScreen.backingScaleFactor ?: 2;
    w = EvenPoints(w, scale);
    h = EvenPoints(h, scale);

    auto t = std::make_unique<Tab>();
    t->mgr = this;
    t->id = id;
    NSPoint parked = Parked(w, h);
    PBHShadowWindow* win = MakeParkedWindow(parked, w, h);
    t->window = win;
    t->client = new PageClient(id, origin, sink_, t.get());
    // A malformed list costs the tab its history, never the tab.
    if (!t->history.Restore(a, url)) Log("tab %s: saved history ignored (malformed)", id.c_str());
    if (url == "about:blank") {
      t->client->AllowInitialBlank();
    } else if (origin == Origin::Agent) {
      t->client->RequestOrigin(origin, url);
    }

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
    if (Verdict v = CheckNavigation(*url, origin, NavEntry::Nav, PrivateHostKey(*url)); v != Verdict::Allow) {
      Log("tab %s: nav refused (%s, origin %s)", t->id.c_str(), VerdictReason(v),
          origin == Origin::Agent ? "agent" : "person");
      return reply(OpReply::Error(kCodeBlocked, VerdictReason(v)));
    }
    if (!t->CanQueue()) return reply(OpReply::Error(kCodeBusy, "too many ops before the page exists"));
    // Agent now; Person from the next main-frame navigation (page_rules.h).
    std::string u = *url;
    t->client->RequestOrigin(origin, u);
    t->DropStep();
    t->WhenReady(nullptr, [t, u] { t->browser->GetMainFrame()->LoadURL(u); });
    reply(OpReply::Ok());
  }

  void History(Tab* t, const std::string& op, const StringMap& a, ReplyFn reply) {
    Origin origin;
    if (!OriginArg(a, t->client->origin(), &origin)) return reply(OpReply::Error(kCodeInvalidRequest, "bad origin"));
    if (!t->CanQueue()) return reply(OpReply::Error(kCodeBusy, "too many ops before the page exists"));
    if (op != "reload") {
      t->WhenReady(nullptr, [t, op, origin] { t->GoHistory(op == "back", origin); });
      return reply(OpReply::Ok());
    }
    t->client->RequestReload(origin);
    t->DropStep();
    const auto fresh = a.find("fresh");
    const bool ignoreCache = fresh != a.end() && fresh->second == "true";
    t->WhenReady(nullptr, [t, ignoreCache] { ignoreCache ? t->browser->ReloadIgnoreCache() : t->browser->Reload(); });
    reply(OpReply::Ok());
  }

  void Geometry(Tab* t, const StringMap& a, ReplyFn reply) {
    std::optional<GeometryArgs> g = GeometryArgsFrom(a, t->window.backingScaleFactor ?: 2);
    if (!g) return reply(OpReply::Error(kCodeInvalidRequest, "geometry needs w,h (1...16384) [scale 1...4] [x,y]"));
    double w = EvenPoints(g->w, g->scale);
    double h = EvenPoints(g->h, g->scale);
    NSRect f = t->window.frame;
    // Screen origin optional (bottom-left, points), kept for the viewer; without a viewer the window stays parked off
    // every display (#344).
    if (g->has_origin) {
      t->hasViewerOrigin = true;
      t->viewerOrigin = NSMakePoint(std::round(g->x), std::round(g->y));
    }
    if (g->has_below && g->below > 0) t->viewerBelow = static_cast<NSInteger>(g->below);
    bool viewed = t->Viewed();
    NSPoint o = !viewed ? Parked(w, h) : (t->hasViewerOrigin ? t->viewerOrigin : f.origin);
    [t->window setFrame:NSMakeRect(o.x, o.y, w, h) display:NO];
    if (viewed && g->has_below && g->below > 0) [t->window orderWindow:NSWindowBelow relativeTo:t->viewerBelow];
    if (t->browser) t->browser->GetHost()->WasResized();
    t->PollLayer();
    reply(OpReply::Ok({{"w", Num(w)}, {"h", Num(h)}, {"backing", Num(t->window.backingScaleFactor)}}));
  }

  void Zoom(Tab* t, const StringMap& a, ReplyFn reply) {
    std::optional<double> zoom = ZoomArg(a);
    if (!zoom) return reply(OpReply::Error(kCodeInvalidRequest, "zoom needs level (-10...10)"));
    double level = *zoom;
    if (!t->CanQueue()) return reply(OpReply::Error(kCodeBusy, "too many ops before the page exists"));
    t->WhenReady(nullptr, [t, level] { t->browser->GetHost()->SetZoomLevel(level); });
    reply(OpReply::Ok());
  }

  void Viewer(Tab* t, const StringMap& a, ReplyFn reply) {
    std::optional<bool> on = ViewerArg(a);
    if (!on) return reply(OpReply::Error(kCodeInvalidRequest, "viewer needs attached (true|false)"));
    t->Cancel(broker_.SetViewer(t->id, *on), true);
    if (!*on) t->EndDrag();  // its button up never comes
    t->Place();
    Log("tab %s: viewer %s", t->id.c_str(), *on ? "attached" : "detached");
    reply(OpReply::Ok({{"attached", *on ? "true" : "false"}}));
  }

  void AnswerOp(Tab* t, const StringMap& a, ReplyFn reply) {
    std::optional<uint64_t> nid = NativeIdArg(a);
    if (!nid) return reply(OpReply::Error(kCodeInvalidRequest, "answer needs id"));
    std::optional<NativePending> p = broker_.Peek(t->id, *nid);
    auto it = t->native.find(*nid);
    if (!p || it == t->native.end()) {
      // Unknown, answered, cancelled or expired (the viewer may race a timeout): ignored.
      if (p) broker_.Take(t->id, *nid);
      return reply(OpReply::Ok({{"applied", "false"}}));
    }
    std::optional<NativeAnswer> answer = ParseNativeAnswer(p->kind, it->second.mode, it->second.items.size(), a);
    if (!answer) return reply(OpReply::Error(kCodeInvalidRequest, "answer does not fit the request"));
    broker_.Take(t->id, *nid);
    t->Answer(*nid, &*answer);
    reply(OpReply::Ok({{"applied", "true"}}));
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
    // The H.264 encoder takes at most a 4K frame's area (4096x2304): CastArgsFrom scales a larger budget into it, so
    // no frame is asked for that the encoder can't take.
    std::optional<CastArgs> ca = CastArgsFrom(a, t->cast.bitrate);
    if (!ca) {
      return reply(OpReply::Error(kCodeInvalidRequest, "maxw/maxh 1...4096, bitrate 1e5...1e8"));
    }
    double mw = ca->maxw, mh = ca->maxh, bitrate = ca->bitrate;
    if (!t->cast.casting) {
      NSString* label = Arg(a, "label") ? NS(*Arg(a, "label")) : NS(t->id);
      t->cast.label = label.length <= 64 ? label : [label substringToIndex:64];
      t->cast.bitrate = static_cast<int>(bitrate);
    }
    [t->cast startWithMaxW:static_cast<int>(mw) maxH:static_cast<int>(mh)];
    reply(OpReply::Ok({{"casting", "true"}, {"maxw", Num(mw)}, {"maxh", Num(mh)}}));
  }

  // cdp_policy.h CdpRefusal on the parsed call; refusals get {"error":{code,message}} like a DevTools error.
  // The parsed call for cdp_policy.h; *script = the evaluate/callFunctionOn script bytes (for the audit hash; an
  // unencodable string is converted lossily, its policy length is the UTF-8 upper bound).
  static CdpCall CdpCallFor(NSString* method, NSDictionary* params, BOOL hasSession, std::string* script_bytes) {
    CdpCall call;
    call.method = Std(method);
    call.has_session = hasSession;
    for (id key in params) {
      if (NSString* name = JStr(key)) call.names_context = call.names_context || IsContextParam(Std(name));
    }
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
    if (id data = params[@"data"]) {
      call.has_data = true;
      NSDictionary* dict = [data isKindOfClass:NSDictionary.class] ? data : nil;
      call.data_is_object = dict != nil;
      if (id files = dict[@"files"]) {
        NSArray* list = JArr(files);
        call.files_state = !list ? CdpCall::FilesState::WrongType
                                 : (list.count == 0 ? CdpCall::FilesState::EmptyArray : CdpCall::FilesState::NonEmpty);
      }
    }
    // Runtime.evaluate `expression` / callFunctionOn `functionDeclaration`: only the length is policy here.
    NSString* scriptKey = call.method == "Runtime.callFunctionOn" ? @"functionDeclaration" : @"expression";
    if (NSString* script = JStr(params[scriptKey])) {
      call.has_script = true;
      NSUInteger bytes = [script lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
      // Defence in depth: the JSON parser currently rejects lone surrogates first. If one ever arrives, 0 bytes for a
      // non-empty string = not encodable: count the UTF-8 upper bound, never let it pass the cap.
      if (bytes == 0 && script.length > 0) bytes = script.length * 3;
      call.script_len = bytes;
      NSData* d = [script dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES];
      script_bytes->assign(static_cast<const char*>(d.bytes), d.length);
    }
    return call;
  }

  static void CdpReplyJson(const ReplyFn& reply, NSDictionary* error) {
    NSData* d = [NSJSONSerialization dataWithJSONObject:@{@"error" : error} options:0 error:nil];
    reply(OpReply::Ok({{"m", d ? std::string(static_cast<const char*>(d.bytes), d.length) : "{\"error\":{}}"}}));
  }

  void Cdp(Tab* t, const StringMap& a, ReplyFn reply) {
    const std::string* raw = Arg(a, "m");
    if (!raw || raw->size() > kMaxCDPCall) return reply(OpReply::Error(kCodeInvalidRequest, "cdp needs m (JSON)"));
    // #537 `site`: the URL the daemon authorized (absent = its gate is off), checked against the committed main frame.
    const std::string* site = Arg(a, "site");
    if (site && site->size() > kMaxNavUrl) return reply(OpReply::Error(kCodeInvalidRequest, "cdp site too long"));
    // No page yet: the whole call (site, gate, audit) runs at dispatch, once the browser exists.
    if (!t->browser) {
      if (!t->CanQueue()) return reply(OpReply::Error(kCodeBusy, "too many ops before the page exists"));
      t->WhenReady(reply, [this, t, a, reply] { Cdp(t, a, reply); });
      return;
    }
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
    // Policy, then the per-tab evaluate rate limit (CdpGate), once per call: a queued call is not checked again.
    std::string script;
    CdpCall call = CdpCallFor(method, params, m[@"sessionId"] != nil, &script);
    // Site first (a call on a page that changed sites spends no rate token), then the policy and rate limit.
    std::optional<CdpError> err;
    if (site) {
      CefRefPtr<CefFrame> main = t->browser->GetMainFrame();
      err = CdpSiteRefusal(*site, main ? Str(main->GetURL()) : "");
    }
    const bool site_refused = err.has_value();
    if (!err) err = CdpGate(call, t->client->origin(), t->evalLimiter, gNowSeconds(), t->client->page_key());
    if (!err && IsAgentInput(call.method)) t->sectionClicks.AgentInput();
    if (IsAuditedCdpMethod(call.method)) {
      cdp_audited_++;
      Log("%s", AuditLine(t->id, call.method, script, err).c_str());  // hash only, never the script
    }
    if (err) {
      if (!site_refused && err->code == -32000) cdp_rate_limited_++;  // the only -32000 CdpGate returns
      Log("tab %s: cdp %s refused (%s)", t->id.c_str(), call.method.c_str(), err->message.c_str());
      return CdpReplyJson(reply, @{@"code" : @(err->code), @"message" : NS(err->message)});
    }
    if (call.method.starts_with("Input.") && !call.method.starts_with("Input.dispatchMouse")) t->Typed();
    Send(t, method, params, session, std::move(reply));
  }

  // #317: a remote viewer's input (person origin) as CDP Input.* over the tab's own DevTools channel, never through
  // CdpGate or the agent's cdpEvents flag. Positions arrive as page fractions; mapped to CSS px with the pane size and
  // the page zoom. copy/cut read (and cut deletes) the selection with the fixed SelectionScript.
  void RemoteInputOp(Tab* t, const StringMap& given, ReplyFn reply) {
    StringMap a = given;
    @try {
      if (!NoteInput(t, a, [&] { return RemoteInput(a); })) {
        input_refused_++;
        return reply(OpReply::Error(kCodeInvalidRequest, "malformed input name"));
      }
      if (!t->browser || !t->devtools || !t->window) {
        input_refused_++;
        return reply(OpReply::Error(kCodeInvalidRequest, "tab has no page yet"));
      }
      NSSize pane = t->window.contentView.bounds.size;
      std::optional<RemoteInputDesc> d =
          ParseRemoteInput(a, pane.width, pane.height, t->browser->GetHost()->GetZoomLevel());
      if (!d) {
        input_refused_++;
        return reply(OpReply::Error(kCodeInvalidRequest, "malformed remote input"));
      }
      using K = RemoteInputDesc::Kind;
      if (d->kind == K::Mouse && d->type == "mouseMoved" && d->button == "none") t->EndDrag();
      if (d->kind == K::Mouse && (d->button == "left" || d->type == "mouseMoved")) {
        DragPhase phase = d->type == "mousePressed"    ? DragPhase::Down
                          : d->type == "mouseReleased" ? DragPhase::Up
                                                       : DragPhase::Move;
        if (t->DragTakes(phase, d->x, d->y, d->modifiers)) return reply(OpReply::Ok());
      }
      if (d->kind == K::Key && d->code == "Escape" && t->EscapeTakes(d->type != "keyUp")) return reply(OpReply::Ok());
      if (t->devtools.pendingCount >= kPBHMaxPendingCalls) {
        return reply(OpReply::Error(kCodeInvalidRequest, "remote input failed"));
      }
      if (d->kind == K::Key || d->kind == K::Text || d->kind == K::Compose) t->Typed();
      NSString* method = nil;
      NSMutableDictionary* p = [NSMutableDictionary dictionary];
      auto str = [](const std::string& s) {
        // Byte-exact (NS() stops at a NUL; text may hold one).
        return [[NSString alloc] initWithBytes:s.data() length:s.size() encoding:NSUTF8StringEncoding] ?: @"";
      };
      switch (d->kind) {
        case K::Mouse:
          method = @"Input.dispatchMouseEvent";
          [p addEntriesFromDictionary:@{
            @"type" : str(d->type), @"x" : @(d->x), @"y" : @(d->y), @"button" : str(d->button),
            @"clickCount" : @(d->clicks), @"modifiers" : @(d->modifiers)
          }];
          break;
        case K::Wheel:
          method = @"Input.dispatchMouseEvent";
          [p addEntriesFromDictionary:@{
            @"type" : @"mouseWheel", @"x" : @(d->x), @"y" : @(d->y), @"deltaX" : @(d->dx), @"deltaY" : @(d->dy),
            @"modifiers" : @(d->modifiers)
          }];
          break;
        case K::Key: {
          method = @"Input.dispatchKeyEvent";
          [p addEntriesFromDictionary:@{
            @"type" : str(d->type), @"windowsVirtualKeyCode" : @(d->vk), @"code" : str(d->code), @"key" : str(d->key),
            @"modifiers" : @(d->modifiers)
          }];
          if (!d->text.empty()) p[@"text"] = str(d->text);
          if (d->location != 0) p[@"location"] = @(d->location);
          if (!d->commands.empty()) {
            NSMutableArray* cmds = [NSMutableArray array];
            for (const std::string& c : d->commands) [cmds addObject:str(c)];
            p[@"commands"] = cmds;
          }
          break;
        }
        case K::Text:
          method = @"Input.insertText";
          p[@"text"] = str(d->text);
          break;
        case K::Compose:
          method = @"Input.imeSetComposition";
          [p addEntriesFromDictionary:@{
            @"text" : str(d->text), @"selectionStart" : @(d->start), @"selectionEnd" : @(d->end)
          }];
          break;
        case K::Copy:
        case K::Cut:
          method = @"Runtime.evaluate";
          [p addEntriesFromDictionary:@{
            @"expression" : NS(SelectionScript(d->kind == K::Cut)), @"returnByValue" : @YES
          }];
          break;
      }
      const bool selection = d->kind == K::Copy || d->kind == K::Cut;
      ReplyFn r = reply;
      int mid = [t->devtools send:method
                           params:p
                        sessionId:nil
                             then:^(BOOL ok, NSData* json) {
                               if (!ok) return r(OpReply::Error(kCodeInvalidRequest, "remote input failed"));
                               if (!selection) return r(OpReply::Ok());
                               r(OpReply::Ok({{"text", SelectionText(json)}}));
                             }];
      if (!mid) reply(OpReply::Error(kCodeInvalidRequest, "remote input failed"));
    } @catch (NSException* e) {
      Log("tab %s: remote input exception %s", t->id.c_str(), e.reason.UTF8String ?: "");
      reply(OpReply::Error(kCodeInvalidRequest, "remote input failed"));
    }
  }

  void FindOp(Tab* t, const StringMap& a, ReplyFn reply) {
    std::optional<FindArgs> f = ParseFind(a);
    if (!f) return reply(OpReply::Error(kCodeInvalidRequest, "malformed find"));
    if (!t->browser) return reply(OpReply::Error(kCodeInvalidRequest, "tab has no page yet"));
    t->Find(*f, std::move(reply));
  }

  void SectionOp(Tab* t, const StringMap& a, ReplyFn reply) {
    const std::string* url = Arg(a, "url");
    const std::string* state = Arg(a, "state");
    if (!url || !state || a.size() != 2 || url->empty() != state->empty() || url->size() > kMaxNavUrl ||
        state->size() > kMaxSectionState || (!state->empty() && !JDict(Json(*state)))) {
      return reply(OpReply::Error(kCodeInvalidRequest, "malformed section"));
    }
    if (!t->browser || !t->devtools) return reply(OpReply::Error(kCodeInvalidRequest, "tab has no page yet"));
    t->sectionURL = url->substr(0, url->find('#'));
    t->sectionState = *state;
    t->ShowSection();
    reply(OpReply::Ok());
  }

  void AppearanceOp(Tab* t, const StringMap& a, ReplyFn reply) {
    std::optional<std::string> scheme = AppearanceScheme(a);
    if (!scheme) return reply(OpReply::Error(kCodeInvalidRequest, "malformed appearance"));
    @try {
      if (!t->browser || !t->devtools) return reply(OpReply::Error(kCodeInvalidRequest, "tab has no page yet"));
      if (t->devtools.pendingCount >= kPBHMaxPendingCalls) {
        return reply(OpReply::Error(kCodeInvalidRequest, "appearance failed"));
      }
      NSString* value = [[NSString alloc] initWithBytes:scheme->data() length:scheme->size() encoding:NSUTF8StringEncoding];
      NSDictionary* p = @{@"features" : @[ @{@"name" : @"prefers-color-scheme", @"value" : value ?: @""} ]};
      ReplyFn r = reply;
      int mid = [t->devtools send:@"Emulation.setEmulatedMedia"
                           params:p
                        sessionId:nil
                             then:^(BOOL ok, NSData*) {
                               r(ok ? OpReply::Ok() : OpReply::Error(kCodeInvalidRequest, "appearance failed"));
                             }];
      if (!mid) reply(OpReply::Error(kCodeInvalidRequest, "appearance failed"));
    } @catch (NSException* e) {
      Log("tab %s: appearance exception %s", t->id.c_str(), e.reason.UTF8String ?: "");
      reply(OpReply::Error(kCodeInvalidRequest, "appearance failed"));
    }
  }

  // Answers once: the reply, or `message` after `seconds` (a hung page keeps DevTools calls waiting far longer).
  static ReplyFn Deadline(ReplyFn reply, double seconds, const char* message) {
    auto open = std::make_shared<ReplyFn>(std::move(reply));
    ReplyFn once = [open](const OpReply& r) {
      if (!*open) return;
      ReplyFn f = std::move(*open);
      *open = nullptr;
      f(r);
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      once(OpReply::Error(kCodeInvalidRequest, message));
    });
    return once;
  }

  // One DevTools call whose reply is handed on next turn: sending from inside CEF's observer re-enters Chromium's
  // observer list (screencast.mm ack:). nil = failed, not sent, or not an object.
  static void Ask(PBHDevTools* dt, NSString* method, NSDictionary* params, void (^then)(NSDictionary*)) {
    int mid = [dt send:method
                params:params
             sessionId:nil
                  then:^(BOOL ok, NSData* json) {
                    id parsed = ok && json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
                    dispatch_async(dispatch_get_main_queue(), ^{
                      then([parsed isKindOfClass:NSDictionary.class] ? parsed : nil);
                    });
                  }];
    if (!mid) {
      dispatch_async(dispatch_get_main_queue(), ^{
        then(nil);
      });
    }
  }

  // The string `script` answers in the page's isolated world, nil when it failed. The world is asked for each time:
  // Chromium gives the same one back for its name, and a new one after a navigation. A navigation or close in between
  // fails the call.
  static void Evaluate(PBHDevTools* dt, NSString* script, void (^then)(NSString*)) { EvaluateIn(kElementWorld, dt, script, then); }

 public:
  static void EvaluateIn(const char* worldName, PBHDevTools* dt, NSString* script, void (^then)(NSString*)) {
    Ask(dt, @"Page.getFrameTree", @{}, ^(NSDictionary* tree) {
      NSDictionary* node = JDict(tree[@"frameTree"]);
      NSString* frame = JStr(JDict(node[@"frame"])[@"id"]);
      if (!frame.length) return then(nil);
      Ask(dt, @"Page.createIsolatedWorld", @{@"frameId" : frame, @"worldName" : NS(worldName)}, ^(NSDictionary* world) {
        NSNumber* context = [world[@"executionContextId"] isKindOfClass:NSNumber.class] ? world[@"executionContextId"] : nil;
        if (!context) return then(nil);
        NSDictionary* call = @{
          @"expression" : script, @"contextId" : context, @"returnByValue" : @YES, @"silent" : @YES, @"disableBreaks" : @YES,
          @"timeout" : @(kElementScriptMs)
        };
        Ask(dt, @"Runtime.evaluate", call, ^(NSDictionary* answer) {
          then(answer[@"exceptionDetails"] ? nil : JStr(JDict(answer[@"result"])[@"value"]));
        });
      });
    });
  }

  static id Json(const std::string& text) {
    return [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:text.data() length:text.size()] options:0 error:nil];
  }

 private:
  static void LookUp(PBHDevTools* dt, const ElementLookup& lookup, ReplyFn reply) {
    ReplyFn done = Deadline(std::move(reply), kElementTimeoutSeconds, "element lookup timed out");
    Evaluate(dt, NS(ElementScript(lookup)), ^(NSString* value) {
      NSData* utf8 = [value dataUsingEncoding:NSUTF8StringEncoding];
      std::optional<ArgMap> clean;
      if (utf8) clean = CleanElement(std::string(static_cast<const char*>(utf8.bytes), utf8.length));
      done(clean ? OpReply::Ok(std::move(*clean)) : OpReply::Error(kCodeInvalidRequest, "element lookup failed"));
    });
  }

  static void RunHover(PBHDevTools* dt, std::shared_ptr<HoverLookups> hovers, uint64_t id) {
    auto it = hovers->open.find(id);
    if (it == hovers->open.end()) return;
    LookUp(dt, it->second.first, [dt, hovers, id](const OpReply& r) {
      HoverLane::End end = hovers->lane.Done();
      if (end.answer) AnswerHover(*hovers, id, r);
      if (end.start) RunHover(dt, hovers, *end.start);
    });
  }

  static void AnswerHover(HoverLookups& hovers, uint64_t id, const OpReply& r) {
    auto it = hovers.open.find(id);
    if (it == hovers.open.end()) return;
    ReplyFn reply = std::move(it->second.second);
    hovers.open.erase(it);
    reply(r);
  }

  void ElementOp(Tab* t, const StringMap& a, ReplyFn reply) {
    std::optional<ElementLookup> lookup = ElementArgs(a);
    if (!lookup) return reply(OpReply::Error(kCodeInvalidRequest, "malformed element lookup"));
    if (!t->browser || !t->devtools) return reply(OpReply::Error(kCodeInvalidRequest, "tab has no page yet"));
    if (!lookup->hover) return LookUp(t->devtools, *lookup, std::move(reply));
    HoverLookups& h = *t->hovers;
    const uint64_t id = ++h.next;
    h.open[id] = {std::move(*lookup), std::move(reply)};
    HoverLane::Step step = h.lane.Offer(id);
    if (step.superseded) AnswerHover(h, *step.superseded, OpReply::Error(kCodeSuperseded, "a newer hover lookup"));
    if (step.start) RunHover(t->devtools, t->hovers, *step.start);
  }

  // What the page would lose by a sleep (page_sleep.h): `input`, `media`, `post` "1"|"0". Fails on a page that is loading,
  // hung or gone.
  void SleepCheckOp(Tab* t, const StringMap& a, ReplyFn reply) {
    if (!a.empty()) return reply(OpReply::Error(kCodeInvalidRequest, "sleep.check takes no args"));
    if (!t->browser || !t->devtools) return reply(OpReply::Error(kCodeInvalidRequest, "tab has no page yet"));
    if (t->loading) return reply(OpReply::Error(kCodeBusy, "the page is loading"));
    const std::string post = t->history.ShowsPost() ? "1" : "0";
    ReplyFn done = Deadline(std::move(reply), kElementTimeoutSeconds, "sleep check timed out");
    Evaluate(t->devtools, NS(SleepScript(t->typed, t->heard)), ^(NSString* value) {
      std::optional<ArgMap> clean;
      if (value) clean = CleanSleep(Std(value));
      if (!clean) return done(OpReply::Error(kCodeInvalidRequest, "sleep check failed"));
      (*clean)["post"] = post;
      done(OpReply::Ok(std::move(*clean)));
    });
  }

  // background{on} (page_background.h) → {background: "0"|"1"}, how the page is now. A page in use or playing sound is
  // shown again instead; one that is loading, hung or gone fails and stays as it is.
  void BackgroundOp(Tab* t, const StringMap& a, ReplyFn reply) {
    std::optional<bool> on = BackgroundArg(a);
    if (!on) return reply(OpReply::Error(kCodeInvalidRequest, "background needs on (true|false)"));
    if (!t->browser || !t->devtools) return reply(OpReply::Error(kCodeInvalidRequest, "tab has no page yet"));
    if (!*on) t->BringBack();  // a use: an ask to hide already on its way is refused
    if (!MayHidePage(t->Use())) {
      t->SetHidden(false);
      return reply(OpReply::Ok({{"background", "0"}}));
    }
    if (t->loading) return reply(OpReply::Error(kCodeBusy, "the page is loading"));
    ReplyFn done = Deadline(std::move(reply), kElementTimeoutSeconds, "background check timed out");
    const std::string id = t->id;
    const uint64_t serial = t->serial;
    Evaluate(t->devtools, NS(SleepScript(t->typed, t->heard)), ^(NSString* value) {
      std::optional<ArgMap> clean;
      if (value) clean = CleanSleep(Std(value));
      Tab* now = gManager ? gManager->Live(id, serial) : nullptr;
      if (!clean || !now || now->closing || !now->browser) return done(OpReply::Error(kCodeInvalidRequest, "background check failed"));
      const bool hide = (*clean)["media"] == "0" && MayHidePage(now->Use());  // used meanwhile
      now->SetHidden(hide);
      done(OpReply::Ok({{"background", hide ? "1" : "0"}}));
    });
  }

  // The view as shown, at the page's device pixels: PNG, or JPEG when the PNG is over the DevTools reply limit.
  void CaptureOp(Tab* t, const StringMap& a, ReplyFn reply) {
    // `format: jpeg` (#1666): a small one, for the picture a sleeping tab shows while it wakes.
    const std::string* format = Arg(a, "format");
    if (a.size() > (format ? 1 : 0) || (format && *format != "jpeg")) {
      return reply(OpReply::Error(kCodeInvalidRequest, "capture takes only format: jpeg"));
    }
    if (!t->browser || !t->devtools) return reply(OpReply::Error(kCodeInvalidRequest, "tab has no page yet"));
    PBHDevTools* dt = t->devtools;
    ReplyFn done = Deadline(std::move(reply), kCaptureTimeoutSeconds, "capture timed out");
    if (format) {
      return Ask(dt, @"Page.captureScreenshot", @{@"format" : @"jpeg", @"quality" : @60}, ^(NSDictionary* small) {
        NSString* data = JStr(small[@"data"]);
        if (!data.length) return done(OpReply::Error(kCodeInvalidRequest, "capture failed"));
        done(OpReply::Ok({{"type", "image/jpeg"}, {"data", data.UTF8String}}));
      });
    }
    Ask(dt, @"Page.captureScreenshot", @{@"format" : @"png"}, ^(NSDictionary* png) {
      NSString* data = JStr(png[@"data"]);
      if (data.length) return done(OpReply::Ok({{"type", "image/png"}, {"data", data.UTF8String}}));
      Ask(dt, @"Page.captureScreenshot", @{@"format" : @"jpeg", @"quality" : @85}, ^(NSDictionary* jpeg) {
        NSString* smaller = JStr(jpeg[@"data"]);
        if (!smaller.length) return done(OpReply::Error(kCodeInvalidRequest, "capture failed"));
        done(OpReply::Ok({{"type", "image/jpeg"}, {"data", smaller.UTF8String}}));
      });
    });
  }

  // Runtime.evaluate result -> result.value when a string, else ""; capped at kMaxSelectionBytes UTF-8 bytes.
  static std::string SelectionText(NSData* json) {
    id parsed = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
    NSDictionary* top = [parsed isKindOfClass:NSDictionary.class] ? parsed : nil;
    NSDictionary* res = [top[@"result"] isKindOfClass:NSDictionary.class] ? top[@"result"] : nil;
    NSString* value = JStr(res[@"value"]);
    if (!value || top[@"exceptionDetails"]) return "";
    NSData* utf8 = [value dataUsingEncoding:NSUTF8StringEncoding];  // nil for a lone surrogate
    if (!utf8) return "";
    return TruncateUtf8(std::string(static_cast<const char*>(utf8.bytes), utf8.length), kMaxSelectionBytes);
  }

  void Send(Tab* t, NSString* method, id params, NSString* session, ReplyFn reply) {
    if (!t->devtools) {
      if (t->browser) return CdpReplyJson(reply, @{@"code" : @(-32000), @"message" : @"no DevTools channel"});
      if (!t->CanQueue()) return reply(OpReply::Error(kCodeBusy, "too many ops before the page exists"));
      t->WhenReady(reply, [this, t, method, params, session, reply] { Send(t, method, params, session, reply); });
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
  MediaSink* media_;
  MediaSids sids_;
  std::map<std::string, PendingMedia> pending_media_;  // encodes waiting for their tab's page, by sid
  NativeUiBroker broker_;
  InspectorBridge bridge_;                                       // #415 frontends' loopback listener
  std::map<Tab*, std::unique_ptr<Tab>> inspectorsClosing_;       // closed surfaces waiting for OnBeforeClose
  SingleFlight clearGate_;                 // site.clear: one in flight (open until its browser closed)
  std::shared_ptr<SiteClearJob> clear_;     // the running site.clear, if any
  std::vector<std::shared_ptr<SiteClearJob>> lingering_;  // released jobs whose browser may still call back
  uint64_t cdp_audited_ = 0, cdp_rate_limited_ = 0, input_refused_ = 0;  // stats
  std::map<std::string, std::unique_ptr<Tab>> tabs_;
  std::map<Tab*, std::unique_ptr<Tab>> closing_;  // destroyed, waiting for OnBeforeClose
  NSTimer* poller_ = nil;
  bool quitting_ = false;
  NSTimer* native_timer_ = nil;
  id screens_ = nil;
};

#pragma mark - SiteClearJob

void SiteClearJob::OnAfterCreated(CefRefPtr<CefBrowser> b) {
  browser = b;
  ClearLifecycle::Actions a = life.OnBrowserCreated();
  if (a.close_browser) {  // late (already answered or decided): just close it
    b->GetHost()->CloseBrowser(true);
    return;
  }
  if (!a.run) return;
  devtools = [[PBHDevTools alloc] initWithBrowser:b];
  Run();
}

bool SiteClearJob::DoClose(CefRefPtr<CefBrowser> b) {
  NSView* v = (__bridge NSView*)b->GetHost()->GetWindowHandle();
  dispatch_async(dispatch_get_main_queue(), ^{
    [v removeFromSuperview];
  });
  return true;
}

void SiteClearJob::OnBeforeClose(CefRefPtr<CefBrowser>) {
  [devtools close];  // calls still waiting get an error (ignored: finished)
  devtools = nil;
  browser = nullptr;
  client->DetachObserver();
  [window orderOut:nil];
  [window close];
  window = nil;
  Log("site.clear: browser closed");
  Apply(life.OnBrowserClosed());
}

void SiteClearJob::OnRenderProcessTerminated(CefRefPtr<CefBrowser>, cef_termination_status_t, int, const CefString&) {
  Apply(life.OnCrash());
}

void SiteClearJob::Run() {
  ClearStorage();
  ClearCookies();
}

void SiteClearJob::ClearStorage() {
  std::vector<std::string> origins = SiteOrigins(site);
  storagePending = static_cast<int>(origins.size());
  std::weak_ptr<SiteClearJob> weak = shared_from_this();
  for (const std::string& o : origins) {
    void (^then)(BOOL, NSData*) = ^(BOOL ok, NSData*) {
      std::shared_ptr<SiteClearJob> j = weak.lock();
      if (!j || j->life.finished()) return;
      if (!ok) j->storageOk = false;
      if (--j->storagePending == 0) {
        j->storageDone = true;
        j->Check();
      }
    };
    int sent = [devtools send:@"Storage.clearDataForOrigin"
                       params:@{@"origin" : NS(o), @"storageTypes" : @"all"}
                    sessionId:nil
                         then:then];
    if (!sent) then(NO, nil);  // not sent (closed, pending cap): counts as failed
  }
}

// Network.getAllCookies, then Network.deleteCookies for each cookie whose domain is the site or below it.
void SiteClearJob::ClearCookies() {
  std::weak_ptr<SiteClearJob> weak = shared_from_this();
  void (^then)(BOOL, NSData*) = ^(BOOL ok, NSData* data) {
    std::shared_ptr<SiteClearJob> j = weak.lock();
    if (!j || j->life.finished()) return;
    id parsed = ok && data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSArray* cookies = [parsed isKindOfClass:NSDictionary.class] ? parsed[@"cookies"] : nil;
    if (![cookies isKindOfClass:NSArray.class]) {
      j->cookiesOk = false;
      j->cookiesDone = true;
      return j->Check();
    }
    for (id c in cookies) {
      if (![c isKindOfClass:NSDictionary.class]) continue;
      NSString *name = c[@"name"], *domain = c[@"domain"], *path = c[@"path"];
      if (![name isKindOfClass:NSString.class] || ![domain isKindOfClass:NSString.class]) continue;
      if (!CookieDomainInSite(domain.UTF8String, j->site)) continue;
      // A partitioned (CHIPS) cookie is only deleted when the call carries its partitionKey back (object or string).
      std::string pk;
      id key = c[@"partitionKey"];
      if ([key isKindOfClass:NSDictionary.class] || [key isKindOfClass:NSString.class]) {
        NSData* d = [NSJSONSerialization dataWithJSONObject:key options:NSJSONWritingFragmentsAllowed error:nil];
        if (d) pk.assign(static_cast<const char*>(d.bytes), d.length);
      }
      j->doomed.push_back({name.UTF8String, domain.UTF8String, [path isKindOfClass:NSString.class] ? path.UTF8String : "/", pk});
    }
    j->PumpDeletes();
  };
  if (![devtools send:@"Network.getAllCookies" params:nil sessionId:nil then:then]) then(NO, nil);
}

void SiteClearJob::PumpDeletes() {
  constexpr int kWindow = 32;  // below PBHDevTools' pending cap
  std::weak_ptr<SiteClearJob> weak = shared_from_this();
  while (!life.finished() && nextDelete < doomed.size() && deletesInFlight < kWindow) {
    const Doomed& d = doomed[nextDelete++];
    deletesInFlight++;
    void (^then)(BOOL, NSData*) = ^(BOOL ok, NSData*) {
      std::shared_ptr<SiteClearJob> j = weak.lock();
      if (!j || j->life.finished()) return;
      if (!ok) j->cookiesOk = false;
      j->deletesInFlight--;
      j->PumpDeletes();
    };
    std::string json = DeleteCookieParams(d.name, d.domain, d.path, d.partitionKey);
    NSData* jd = [NSData dataWithBytes:json.data() length:json.size()];
    id params = [NSJSONSerialization JSONObjectWithData:jd options:0 error:nil];
    int sent = [params isKindOfClass:NSDictionary.class] ? [devtools send:@"Network.deleteCookies"
                                                                   params:params
                                                                sessionId:nil
                                                                     then:then]
                                                         : 0;
    if (!sent) then(NO, nil);
  }
  if (!life.finished() && nextDelete >= doomed.size() && deletesInFlight == 0 && !cookiesDone) {
    cookiesDone = true;
    Check();
  }
}

void SiteClearJob::Check() {
  if (life.finished() || !cookiesDone || !storageDone) return;
  failure = ClearFailureMessage(cookiesOk, storageOk);
  Apply(life.OnDevtoolsDone(failure.empty()));
}

OpReply SiteClearJob::Reply() const {
  switch (life.outcome()) {
    case ClearOutcome::Success: return OpReply::Ok();
    case ClearOutcome::Failed: return OpReply::Error(kCodeInvalidRequest, failure);
    case ClearOutcome::TimedOut: return OpReply::Error(kCodeInvalidRequest, "site.clear timed out");
    case ClearOutcome::Shutdown: return OpReply::Error(kCodeShuttingDown, "host is quitting");
    case ClearOutcome::Crashed: return OpReply::Error(kCodeInvalidRequest, "site.clear failed: renderer crashed");
    case ClearOutcome::ClosedUnexpectedly:
    case ClearOutcome::None: break;
  }
  return OpReply::Error(kCodeInvalidRequest, "site.clear failed: browser closed unexpectedly");
}

void SiteClearJob::Apply(const ClearLifecycle::Actions& a) {
  std::shared_ptr<SiteClearJob> keep = shared_from_this();  // freed by the manager next turn, never mid-call
  if (a.close_browser && browser) browser->GetHost()->CloseBrowser(true);
  if (a.release_registry) client->ReleaseRegistry();
  if (a.release_gate) mgr->ClearReleased(this);
  if (a.answer) Answer();
  if (a.forget_job) mgr->ClearForgotten(this);
}

void SiteClearJob::Answer() {
  if (!reply) return;
  ReplyFn r = std::move(reply);
  reply = nullptr;
  r(Reply());
}

#pragma mark - Tab implementation

void Tab::Emit(const char* event, const StringMap& data) { mgr->sink()->Emit(event, id, data); }

void Tab::Close() {
  if (closing && !browser) return;
  closing = true;
  for (PendingOp& p : pending)
    if (p.reply) p.reply(OpReply::Error(kCodeUnknownTab, "tab " + id + " closed"));
  pending.clear();
  [cast stopAll];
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
  AnswerFind();
  if (!isInspector) mgr->CloseInspector(this, nullptr);  // normally gone already (tab.destroy, quit)
  [cast stopAll];
  [devtools close];
  cast = nil;
  devtools = nil;
  browser = nullptr;
  client->DetachObserver();
  [window orderOut:nil];
  [window close];
  window = nil;
  for (auto& [nid, r] : native) Refuse(r);  // #344: anything still open (normally ended by tab.destroy)
  native.clear();
  mgr->Closed(this);
}

// #415: an inspector surface reports only ctx, cursor, text, key.unhandled and inspector.closed (+ PageClient's popup,
// dialog, download.cancelled); never the page events a tab's daemon state is built from.
void Tab::OnTitleChange(CefRefPtr<CefBrowser>, const CefString& title) {
  if (closing || isInspector) return;
  Emit("title", {{"title", ClipEventTitle(Str(title))}});
}

namespace {

// One favicon download (#398); answered on the UI thread. Dropped when the tab is gone or fetched newer candidates.
class FaviconCallback final : public CefDownloadImageCallback {
 public:
  FaviconCallback(Tab* tab, std::weak_ptr<uint64_t> gen, uint64_t expected, std::string page)
      : tab_(tab), gen_(std::move(gen)), expected_(expected), page_(std::move(page)) {}

  void OnDownloadImageFinished(const CefString&, int, CefRefPtr<CefImage> image) override {
    std::shared_ptr<uint64_t> gen = gen_.lock();
    if (!gen || *gen != expected_) return;
    tab_->FaviconDone(page_, image);
  }

 private:
  Tab* tab_;
  std::weak_ptr<uint64_t> gen_;
  uint64_t expected_;
  std::string page_;
  IMPLEMENT_REFCOUNTING(FaviconCallback);
};

}  // namespace

// Candidates for the main frame's page (Chromium adds /favicon.ico when the page declares none). The fetch is a
// cookie-less RT_FAVICON request, so PageClient's resource policy applies to it and its redirects as well.
void Tab::OnFaviconURLChange(CefRefPtr<CefBrowser> b, const std::vector<std::string>& urls) {
  if (closing || !b || isInspector) return;
  uint64_t gen = ++*faviconGen;
  CefRefPtr<CefFrame> main = b->GetMainFrame();
  std::string page = main ? Str(main->GetURL()) : "";
  if (!IsHttpScheme(page)) return;  // the daemon keeps favicons for http(s) pages only
  std::optional<std::string> pick = PickFaviconUrl(urls, client->origin(), client->page_key());
  if (!pick) {
    Emit("favicon", {{"url", ClipEventUrl(page)}, {"png", ""}});
    return;
  }
  b->GetHost()->DownloadImage(*pick, true, kFaviconImageSize, false, new FaviconCallback(this, faviconGen, gen, page));
}

void Tab::FaviconDone(const std::string& page, CefRefPtr<CefImage> image) {
  if (closing) return;
  std::string payload;
  if (image && !image->IsEmpty()) {
    int w = 0, h = 0;
    CefRefPtr<CefBinaryValue> png = image->GetAsPNG(2.0f, true, w, h);
    size_t size = png ? png->GetSize() : 0;
    if (size > 0 && size <= kMaxFaviconPngBytes) {
      std::string bytes(size, '\0');
      png->GetData(bytes.data(), size, 0);
      payload = FaviconPayload(bytes, w, h);
    }
  }
  Emit("favicon", {{"url", ClipEventUrl(page)}, {"png", payload}});
}

void Tab::OnAddressChange(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, const CefString& url) {
  // A surface's url holds its bridge secret: never an event.
  if (!closing && !isInspector && frame && frame->IsMain()) {
    Emit("url", {{"url", ClipEventUrl(Str(url))}});
    SyncHistory();
    if (!sectionState.empty()) ShowSection();
  }
}

void Tab::OnLoadingStateChange(CefRefPtr<CefBrowser>, bool now, bool, bool) {
  if (closing || isInspector) return;
  loading = now;
  if (!now && !sectionState.empty()) ShowSection();  // a reloaded page has no script yet
  loadingSent.clear();
  SyncHistory();
}

// Back and forward as the person has them: with the saved entries. Sent on every load state change, else when one moved.
void Tab::SendLoading() {
  StringMap now = {{"loading", loading ? "true" : "false"},
                   {"back", history.CanBack() ? "true" : "false"},
                   {"forward", history.CanForward() ? "true" : "false"}};
  if (now == loadingSent) return;
  loadingSent = now;
  Emit("loading", now);
}

// The viewer draws the status bar. Not an inspector surface's.
void Tab::OnStatusMessage(CefRefPtr<CefBrowser>, const CefString& value) {
  if (!closing && !isInspector) Emit("status", {{"url", ClipEventUrl(Str(value))}});
}

// The viewer owns the real cursor.
bool Tab::OnCursorChange(CefRefPtr<CefBrowser>, cef_cursor_type_t type) {
  if (!closing) Emit("cursor", {{"type", std::to_string(static_cast<int>(type))}});
  return true;
}

// Input scope: `input` (Replay) is the daemon Person path only; the agent never sends it (agent text goes through cdp,
// where the no-paste rule applies). So the in-host ⌘C/V/X/A/Z handling below is intentional: it is the person's own
// keyboard. The no-paste rule applies to agent cdp only.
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
  if (ShouldEmitKeyUnhandled(ns.keyCode)) {
    Emit("key.unhandled", {{"code", std::to_string(ns.keyCode)},
                           {"chars", Std(ns.characters ?: @"")},
                           {"mods", std::to_string(ModsFrom(ns.modifierFlags))}});
  }
  return true;
}

// Crash recovery is the daemon's (it reloads or recreates the tab); the host only reports.
void Tab::OnRenderProcessTerminated(CefRefPtr<CefBrowser>, cef_termination_status_t status, int code,
                                    const CefString&) {
  if (closing) return;
  if (isInspector) {  // #415: the frontend's renderer: the inspector ends (the page is untouched)
    if (owner) mgr->CloseInspector(owner, kInspectorClosedInspectorCrashed);
    return;
  }
  Cancel(mgr->broker().CancelTab(id), true);  // #344: the page is gone
  drag.Reset();
  AnswerFind();
  find.Stop();
  mgr->EndTabMedia(this);                     // #317: ended (tabClosed); the daemon restarts after its reload
  // The daemon drops the tab's context on a crash: a new one with the next page's first frame.
  surface = nil;
  awaitsFrame = true;
  lastCtx = 0;
  lastBacking = 0;
  const char* s = status == TS_ABNORMAL_TERMINATION ? "abnormal"
                  : status == TS_PROCESS_WAS_KILLED ? "killed"
                  : status == TS_PROCESS_CRASHED    ? "crashed"
                  : status == TS_PROCESS_OOM        ? "oom"
                  : status == TS_EVICTED_FOR_MEMORY ? "oom"
                                                    : "other";
  Emit("tab.crashed", {{"status", s}, {"code", std::to_string(code)}});
  mgr->CloseInspector(this, kInspectorClosedCrashed);  // #415: the inspected page is gone (after tab.crashed)
}

void Tab::OnNavigationBlocked(CefRefPtr<CefBrowser>, const std::string& url, Verdict v, bool redirect) {
  history.Refused(url);
  if (!closing && !isInspector) Emit("nav.blocked", {{"url", ClipEventUrl(url)},{"reason", VerdictReason(v)}, {"redirect", redirect ? "true" : "false"}});
}

bool Tab::Offer(NativeKind kind, const char* event, NativeRequest request, const std::function<NativeArgs(uint64_t)>& data,
                bool holds) {
  if (closing || isInspector) return false;  // #415: a surface's native UI is always policy
  NativeBegin b = mgr->broker().Begin(id, kind, gNowSeconds(), holds);
  Cancel(b.superseded, true);
  if (!b.send) {
    Log("tab %s: %s answered by policy (no viewer, stacked, a second hold or the cap)", id.c_str(), event);
    return false;
  }
  native[b.id] = std::move(request);
  if (!mgr->sink()->Emit(event, id, data(b.id))) {
    // Dropped by the rate limit: never left pending; the caller answers by policy.
    mgr->broker().Take(id, b.id);
    native.erase(b.id);
    Log("tab %s: %s dropped (rate), answered by policy", id.c_str(), event);
    return false;
  }
  mgr->ArmNativeTimer();
  return true;
}

void Tab::Answer(uint64_t nid, const NativeAnswer* a) {
  auto it = native.find(nid);
  if (it == native.end()) return;
  NativeRequest r = std::move(it->second);
  native.erase(it);
  Log("tab %s: native request %llu %s", id.c_str(), static_cast<unsigned long long>(nid), a ? "answered" : "refused");
  if (!a || a->dismiss) return Refuse(r);
  switch (r.kind) {
    case NativeKind::Menu: {
      std::optional<int> choice = MenuChoice(r.items, a->index);
      if (r.menu) {
        if (choice && IsLinkMenuCommand(*choice)) {
          // The host's own items (#1228), never Chromium's model. Copy Link: the viewer copied it already.
          r.menu->Cancel();
          if (*choice == kMenuIdOpenLinkNewTab) client->EmitPopup(r.link, r.linkFrame, Origin::Person, true, true);
        } else if (choice) {
          r.menu->Continue(*choice, EVENTFLAG_NONE);
        } else {
          r.menu->Cancel();
        }
      } else {
        SelectEnd(r.selectRunner, choice ? *choice : -1);  // the hook applies it, then returns
      }
      break;
    }
    case NativeKind::File: {
      if (a->paths.empty()) {
        r.file->Cancel();
        break;
      }
      std::vector<CefString> paths;
      for (const std::string& p : a->paths) paths.emplace_back(p);
      r.file->Continue(paths);
      break;
    }
    case NativeKind::Permission:
      if (r.prompt) r.prompt->Continue(a->allow ? CEF_PERMISSION_RESULT_ACCEPT : CEF_PERMISSION_RESULT_DENY);
      if (r.media) {
        if (a->allow) r.media->Continue(r.mediaBits);
        else r.media->Cancel();
      }
      break;
  }
}

void Tab::Cancel(const std::vector<NativePending>& gone, bool notify) {
  for (const NativePending& p : gone) {
    Answer(p.id, nullptr);
    if (notify) Emit(kEventNativeCancelled, CancelledEvent(p.id));
  }
}

bool Tab::Viewed() { return isInspector ? surfaceViewer : mgr->broker().ViewerAttached(id); }

// #374: a two-finger swipe decided by `swipe` = the person's back/forward (as the `back`/`forward` ops with origin
// person), on the next main-queue turn (never inside Chromium's own callback, `SwipeOverscrolled`); nothing when the
// tab is gone by then or that way has no history.
void Tab::ScheduleSwipe(SwipeNav nav) {
  if (nav == SwipeNav::None) return;
  std::string tab = id;
  const uint64_t self = serial;
  dispatch_async(dispatch_get_main_queue(), ^{
    Tab* t = gManager ? gManager->PageTab(tab) : nullptr;
    if (t && t->serial == self) t->SwipeNavigate(nav);
  });
}

// Only from ScheduleSwipe's block: a live page tab (PageTab), a decided swipe.
void Tab::SwipeNavigate(SwipeNav nav) {
  if (!browser) return;
  const bool back = nav == SwipeNav::Back;
  if (back ? !history.CanBack() : !history.CanForward()) return;
  Log("tab %s: swipe %s", id.c_str(), back ? "back" : "forward");
  GoHistory(back, Origin::Person);
}

// `swipe{dir,progress}` for the viewer's indicator: dir back|forward and 0...1 (1 = lifting the fingers navigates) while a
// swipe with history that way is under way, then once dir "".
void Tab::SendSwipe() {
  const SwipeProgress p = swipe.Progress();
  const bool back = p.nav == SwipeNav::Back;
  const bool shows = p.nav != SwipeNav::None && (back ? history.CanBack() : history.CanForward());
  if (!shows && !swipeShown) return;
  swipeShown = shows;
  Emit("swipe", {{"dir", shows ? (back ? "back" : "forward") : ""}, {"progress", Num(shows ? p.progress : 0)}});
}

// Back/Forward (toolbar, shortcuts, swipe): Chromium's own entry, else the saved one past it, loaded.
void Tab::GoHistory(bool back, Origin origin) {
  if (!browser) return;
  if (history.Busy()) {
    queuedStep = {back, origin};
    return;
  }
  PageHistory::Step step = history.Go(back);
  // Asked even with nowhere to go: an agent's op puts the tab under agent rules either way.
  client->RequestOrigin(origin);
  if (step.kind == PageHistory::Step::Kind::Native) {
    if (back) browser->GoBack();
    else browser->GoForward();
  } else if (step.kind == PageHistory::Step::Kind::Load) {
    Log("tab %s: saved %s", id.c_str(), back ? "back" : "forward");
    browser->GetMainFrame()->LoadURL(step.url);
  }
}

namespace {
class HistoryReader final : public CefNavigationEntryVisitor {
 public:
  bool Visit(CefRefPtr<CefNavigationEntry> entry, bool current, int, int) override {
    if (current) live.index = live.items.size();
    live.items.push_back({Str(entry->GetURL()), Str(entry->GetTitle()), entry->HasPostData()});
    return true;
  }
  LiveHistory live;

 private:
  IMPLEMENT_REFCOUNTING(HistoryReader);
};
}  // namespace

// Reads Chromium's list (synchronous on the UI thread) and reports what changed. A saved step that committed prunes it.
void Tab::SyncHistory() {
  if (closing || isInspector || !browser) return;
  CefRefPtr<HistoryReader> reader = new HistoryReader;
  browser->GetHost()->GetNavigationEntries(reader, false);
  if (history.Update(std::move(reader->live))) {
    std::string tab = id;
    const uint64_t self = serial;
    void (^pruned)(BOOL) = ^(BOOL ok) {
      // Next turn: reading the list from inside CEF's DevTools observer re-enters it.
      dispatch_async(dispatch_get_main_queue(), ^{
        Tab* t = gManager ? gManager->PageTab(tab) : nullptr;
        if (!t || t->serial != self) return;
        if (!ok) Log("tab %s: history not pruned", tab.c_str());
        t->history.Pruned(ok);
        t->SyncHistory();
        if (auto step = std::exchange(t->queuedStep, std::nullopt)) t->GoHistory(step->first, step->second);
      });
    };
    int mid = [devtools send:@"Page.resetNavigationHistory" params:@{} sessionId:nil then:^(BOOL ok, NSData*) { pruned(ok); }];
    if (!mid) pruned(NO);
  }
  SendLoading();
  SendHistory();
}

// `history{back,forward,origin,post}`: what the daemon needs to load this page again as it is.
void Tab::SendHistory() {
  StringMap now = {{"back", history.BackJson()},
                   {"forward", history.ForwardJson()},
                   {"origin", client->origin() == Origin::Agent ? "agent" : "person"},
                   {"post", history.ShowsPost() ? "1" : "0"}};
  if (now == historySent) return;
  historySent = now;
  Emit("history", now);
}

void Tab::OnNavigationStarted(const std::string& url) { history.Started(url); }
void Tab::OnCommitted(bool restored) {
  history.Committed();
  drag.Reset();
  AnswerFind();  // the search ended with its page
  find.Stop();
  typed = restored && everTyped;
  heard = false;
}

PageUse Tab::Use() const {
  return {.viewed = mgr->broker().ViewerAttached(id),
          .casting = static_cast<bool>(cast.casting),
          .inspected = inspector != nullptr,
          .prompting = !native.empty(),
          .idle = std::chrono::duration<double>(std::chrono::steady_clock::now() - used).count()};
}

void Tab::SetHidden(bool hide) {
  if (hide == pageHidden || !browser) return;
  NSView* page = (__bridge NSView*)browser->GetHost()->GetWindowHandle();
  if (!page) return;
  pageHidden = hide;
  if (hide) {
    NSResponder* focus = window.firstResponder;
    hiddenFocus = [focus isKindOfClass:NSView.class] && [static_cast<NSView*>(focus) isDescendantOf:page] ? focus : nil;
  }
  page.hidden = hide;
  if (!hide) {
    if (NSResponder* focus = hiddenFocus) [window makeFirstResponder:focus];
    hiddenFocus = nil;
    PollLayer();
  }
  Log("tab %s: page %s", id.c_str(), hide ? "in the background" : "back");
}

void Tab::BringBack() {
  used = std::chrono::steady_clock::now();
  SetHidden(false);
}

void Tab::Place() {
  if (!window) return;
  NSRect f = window.frame;
  if (Viewed()) {
    if (hasViewerOrigin) [window setFrameOrigin:viewerOrigin];
    if (viewerBelow > 0) [window orderWindow:NSWindowBelow relativeTo:viewerBelow];
  } else {
    [window setFrameOrigin:mgr->Parked(f.size.width, f.size.height)];
    [window orderBack:nil];
  }
}

bool Tab::RunContextMenu(CefRefPtr<CefBrowser>, CefRefPtr<CefContextMenuParams> params, CefRefPtr<CefMenuModel> model,
                         CefRefPtr<CefRunContextMenuCallback> callback) {
  std::vector<RawMenuItem> raw;
  for (size_t i = 0; i < model->GetCount(); i++) {
    cef_menu_item_type_t type = model->GetTypeAt(i);
    RawMenuType t = type == MENUITEMTYPE_COMMAND     ? RawMenuType::Command
                    : type == MENUITEMTYPE_CHECK     ? RawMenuType::Check
                    : type == MENUITEMTYPE_RADIO     ? RawMenuType::Radio
                    : type == MENUITEMTYPE_SEPARATOR ? RawMenuType::Separator
                    : type == MENUITEMTYPE_SUBMENU   ? RawMenuType::Submenu
                                                     : RawMenuType::Other;
    raw.push_back({t, model->GetCommandIdAt(i), Str(model->GetLabelAt(i)), model->IsVisibleAt(i), model->IsEnabledAt(i),
                   model->IsCheckedAt(i)});
  }
  std::string link = (params->GetTypeFlags() & CM_TYPEFLAG_LINK) ? Str(params->GetLinkUrl()) : "";
  std::vector<MenuItem> items = WithLinkItems(FlattenContextMenu(raw), link);
  if (items.empty()) return false;
  NativeRequest r;
  r.kind = NativeKind::Menu;
  r.items = items;
  r.menu = callback;
  r.link = link;
  r.linkFrame = Str(params->GetFrameUrl());
  int x = params->GetXCoord(), y = params->GetYCoord();
  return Offer(NativeKind::Menu, kEventMenu, std::move(r), [&](uint64_t nid) { return ContextMenuEvent(nid, x, y, items); });
}

bool Tab::RunSelect(NSView* view, NSMenu* menu, ::id runner, NSRect bounds, int selected, double font_size) {
  if (!window || closing || isInspector) return false;
  NSRect r = [view convertRect:bounds toView:nil];
  NativeRect pane = FlipToTopLeft({r.origin.x, r.origin.y, r.size.width, r.size.height}, window.contentView.bounds.size.height);
  std::vector<RawMenuItem> raw;
  int index = 0;
  for (NSMenuItem* item in menu.itemArray) {
    raw.push_back({item.separatorItem ? RawMenuType::Separator : RawMenuType::Command, index++, Std(item.title ?: @""),
                   !item.hidden, item.enabled, item.state == NSControlStateValueOn});
  }
  std::vector<MenuItem> items = SelectMenuItems(raw);
  if (items.empty()) return false;
  NativeRequest req;
  req.kind = NativeKind::Menu;
  req.items = items;
  req.selectRunner = runner;
  return Offer(NativeKind::Menu, kEventMenu, std::move(req),
               [&](uint64_t nid) { return SelectMenuEvent(nid, pane, font_size, selected, items); }, /*holds=*/true);
}

bool Tab::ForgetSelect(::id runner) {
  for (auto& [nid, r] : native) {
    if (r.kind != NativeKind::Menu || r.menu || r.selectRunner != runner) continue;
    uint64_t gone = nid;
    native.erase(gone);
    mgr->broker().Take(id, gone);
    Log("tab %s: held select %llu ended without an answer", id.c_str(), static_cast<unsigned long long>(gone));
    Emit(kEventNativeCancelled, CancelledEvent(gone));
    return true;
  }
  return false;
}

bool Tab::OnFileDialog(CefRefPtr<CefBrowser>, FileMode mode, const std::string& title, const std::string& default_path,
                       const std::vector<std::string>& filters, const std::vector<std::string>& extensions,
                       CefRefPtr<CefFileDialogCallback> callback) {
  std::vector<std::string> exts = NormalizeExtensions(filters, extensions);
  NativeRequest r;
  r.kind = NativeKind::File;
  r.mode = mode;
  r.file = callback;
  // The raw path: FileEvent keeps its file name only (DefaultFileName, applied once).
  return Offer(NativeKind::File, kEventFile, std::move(r),
               [&](uint64_t nid) { return FileEvent(nid, mode, title, default_path, exts); });
}

bool Tab::OnPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t prompt_id, const std::string& origin, uint32_t bits,
                             CefRefPtr<CefPermissionPromptCallback> callback) {
  std::vector<std::string> kinds = PromptPermissionKinds(bits);
  if (kinds.empty()) return false;
  NativeRequest r;
  r.kind = NativeKind::Permission;
  r.prompt = callback;
  r.promptID = prompt_id;
  return Offer(NativeKind::Permission, kEventPermission, std::move(r), [&](uint64_t nid) { return PermissionEvent(nid, origin, kinds); });
}

bool Tab::OnMediaAccess(CefRefPtr<CefBrowser>, const std::string& origin, uint32_t bits, CefRefPtr<CefMediaAccessCallback> callback) {
  std::vector<std::string> kinds = MediaPermissionKinds(bits);
  if (kinds.empty()) return false;
  NativeRequest r;
  r.kind = NativeKind::Permission;
  r.media = callback;
  r.mediaBits = bits;
  return Offer(NativeKind::Permission, kEventPermission, std::move(r), [&](uint64_t nid) { return PermissionEvent(nid, origin, kinds); });
}

// Chromium ended a prompt we hold (navigation, close): nothing to answer, the viewer drops its UI.
void Tab::OnPermissionDismissed(CefRefPtr<CefBrowser>, uint64_t prompt_id) {
  for (auto& [nid, r] : native) {
    if (r.kind != NativeKind::Permission || !r.prompt || r.promptID != prompt_id) continue;
    uint64_t gone = nid;
    native.erase(gone);
    mgr->broker().Take(id, gone);
    Emit(kEventNativeCancelled, CancelledEvent(gone));
    return;
  }
}

// The page's surface to the viewer's context, one context per page view: its new id tells the viewer to drop input queued
// for the old page and send the focus again. `fresh`: Chromium just showed a frame. Polled too: a page restored by
// Back/Forward may come back without drawing.
void Tab::PollLayer(bool fresh) {
  // Hidden (#1667), no page view counts as shown: the last picture stays.
  if (!window || closing || pageHidden) return;
  // The shown page's own view (FindView: a back/forward cache page keeps its hidden one in the same window).
  NSView* web = FindView(window.contentView, @"RenderWidgetHostViewCocoa");
  if (awaitsFrame && !fresh && (web == surfaceView || web.hiddenOrHasHiddenAncestor)) return;
  CALayer* shown = web ? FindSurfaceLayer(web.layer) : nil;
  if (shown && (fresh || shown != surface.source)) {
    awaitsFrame = false;
    if (!surface || web != surfaceView) {
      // The old page stays until the viewer has the new one.
      if (PBHPageSurface* old = surface) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ (void)old; });
      surface = [PBHPageSurface new];
      surfaceView = web;
    }
    [surface show:shown scale:window.backingScaleFactor];
    [cast surfaceChanged];
  }
  uint32_t ctx = surface.contextId;
  if (!ctx) return;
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
  __weak PBHShadowWindow* w = window;
  cast.pageColorSpace = ^CGColorSpaceRef {
    NSColorSpace* space = w.screen.colorSpace ?: NSScreen.screens.firstObject.colorSpace;  // parked: the main display's
    return space.CGColorSpace;
  };
  Tab* tab = this;  // the Tab outlives devtools (closed in OnBeforeClose), which outlives the cast's sessions
  cast.surface = ^IOSurfaceRef {
    CALayer* shown = tab->surface.source;
    return shown ? (__bridge IOSurfaceRef)shown.contents : nullptr;
  };
  cast.onStill = ^(NSString* sid, NSData* png, int width, int height, uint32_t content) {
    if (gManager) gManager->SendStill(Std(sid), png, width, height, content);
  };
  // Page events reach the owner only once it sent a cdp call on this tab.
  devtools.onEvent = ^(NSString* method, const void* params, size_t size) {
    if ([method isEqualToString:@"Input.dragIntercepted"]) return tab->DragIntercepted(params, size);
    if ([method isEqualToString:@"Runtime.bindingCalled"]) return tab->SectionClicked(params, size);  // never to the owner
    if (IsDroppedDevToolsEvent(Std(method))) return;  // Network.*: never to the owner
    if (!tab->cdpEvents || tab->closing || size > kMaxCDPEvent) return;
    tab->Emit("cdp", {{"m", "{\"method\":" + JsonString(Std(method)) + ",\"params\":" + Raw(params, size) + "}"}});
  };
  [devtools send:@"Input.setInterceptDrags" params:@{@"enabled" : @YES}];
  Log("tab %s: devtools attached (in-process, no debugging port)", id.c_str());
}

// helpers/issue-section, unchanged, in the app's Resources, with this host as the connection. The daemon follows the tab's
// address itself, so the script asks for nothing.
static NSString* SectionScript() {
  static NSString* script = [] {
    NSMutableString* all = [NSMutableString string];
    for (NSString* name in @[ @"github", @"section" ]) {
      NSURL* file = [NSBundle.mainBundle URLForResource:name withExtension:@"js" subdirectory:@"issue-section"];
      NSString* text = file ? [NSString stringWithContentsOfURL:file encoding:NSUTF8StringEncoding error:nil] : nil;
      if (!text) {
        Log("section: script %s missing", name.UTF8String);
        return @"";
      }
      [all appendFormat:@"%@\n", text];
    }
    [all appendFormat:@"globalThis.percolatorShown = percolatorSection(percolatorSites.github, {ask() {}, act(click) { %s(JSON.stringify(click)); }});",
                      kSectionBinding];
    return (NSString*)all;
  }();
  return script;
}

// Draws `sectionState` in the page, adding the script to a document that hasn't got it. Only while the page is the one the
// daemon named: after a navigation nothing is added until it says so again. Not from inside the DevTools observer.
void Tab::ShowSection() {
  const uint64_t ask = ++sectionAsk, self = serial;
  if (closing || isInspector || !browser || !devtools) return;
  const bool off = sectionState.empty();
  if (off && !sectionBound) return;  // never had one
  if (!off) {
    CefRefPtr<CefFrame> main = browser->GetMainFrame();
    std::string shown = main ? Str(main->GetURL()) : "";
    if (shown.substr(0, shown.find('#')) != sectionURL) return;
    sectionBound = true;
  }
  NSString* update = [NSString stringWithFormat:@"globalThis.percolatorShown ? (percolatorShown.update(%@), 'yes') : 'no'",
                                                off ? @"null" : NS(sectionState)];
  std::string tab = id;
  TabManagerImpl::EvaluateIn(kSectionWorld, devtools, update, ^(NSString* had) {
    Tab* t = gManager ? gManager->Live(tab, self) : nullptr;
    if (!t || t->sectionAsk != ask || off) return;
    // After the world is made: only one that exists gets it. Every time: Chromium drops it with the inspector's Runtime.disable.
    [t->devtools send:@"Runtime.addBinding" params:@{@"name" : NS(kSectionBinding), @"executionContextName" : NS(kSectionWorld)}];
    if (![had isEqualToString:@"no"] || !SectionScript().length) return;
    TabManagerImpl::EvaluateIn(kSectionWorld, t->devtools, [NSString stringWithFormat:@"%@\n%@", SectionScript(), update], ^(NSString* now) {
      if (![now isEqualToString:@"yes"]) Log("tab %s: section not drawn", tab.c_str());
    });
  });
}

// The script says it was clicked. Only the host's own record of the person's input makes that true (section_click.h).
void Tab::SectionClicked(const void* params, size_t size) {
  if (closing || sectionURL.empty() || size > kMaxSectionState) return;
  NSDictionary* called = JDict([NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:params length:size] options:0 error:nil]);
  NSString* payload = JStr(called[@"payload"]);
  if (!payload || ![JStr(called[@"name"]) isEqualToString:NS(kSectionBinding)]) return;
  NSDictionary* click = JDict(TabManagerImpl::Json(Std(payload)));
  NSString* action = JStr(click[@"action"]);
  NSString* issue = JStr(click[@"issue"]);
  auto number = [](::id value) { return [value isKindOfClass:NSNumber.class] ? [value doubleValue] : std::nan(""); };
  std::optional<std::string> by = sectionClicks.Take(
      {[click[@"key"] isEqual:@YES] != NO, number(click[@"x"]), number(click[@"y"])}, gNowSeconds());
  if (!by || !issue || Std(issue).size() > kMaxSectionIssue || !([action isEqualToString:@"show"] || [action isEqualToString:@"start"])) {
    return Log("tab %s: section click refused", id.c_str());
  }
  Emit("section.click", {{"by", *by}, {"action", Std(action)}, {"issue", Std(issue)}});
}

// Chromium's drag of this page, handed over instead of started (page_drag.h). Next turn: this is inside CEF's DevTools
// observer, and a send from there re-enters it.
void Tab::DragIntercepted(const void* params, size_t size) {
  NSData* json = [NSData dataWithBytes:params length:size];
  std::string tab = id;
  const uint64_t self = serial;
  dispatch_async(dispatch_get_main_queue(), ^{
    Tab* t = gManager ? gManager->Live(tab, self) : nullptr;
    if (!t) return;
    NSDictionary* data = JDict(JDict([NSJSONSerialization JSONObjectWithData:json options:0 error:nil])[@"data"]);
    if (!data) return Log("tab %s: drag without data", tab.c_str());
    t->dragData = data;
    t->drag.Started();
    t->PumpDrag();
  });
}

void Tab::PumpDrag() {
  std::optional<DragCall> call = drag.Next();
  if (!call) return;
  std::string tab = id;
  const uint64_t self = serial;
  void (^sent)(BOOL) = ^(BOOL ok) {
    dispatch_async(dispatch_get_main_queue(), ^{
      Tab* t = gManager ? gManager->Live(tab, self) : nullptr;
      if (!t) return;
      if (!ok) Log("tab %s: drag call refused", tab.c_str());
      t->drag.Done();
      t->PumpDrag();
    });
  };
  int mid = [devtools send:@"Input.dispatchDragEvent"
                    params:@{
                      @"type" : NS(DragCallType(call->kind)), @"x" : @(call->x), @"y" : @(call->y),
                      @"modifiers" : @(call->modifiers), @"data" : dragData ?: @{}
                    }
                 sessionId:nil
                      then:^(BOOL ok, NSData*) {
                        sent(ok);
                      }];
  if (!mid) sent(NO);
}

bool Tab::DragTakes(DragPhase phase, double x, double y, int modifiers) {
  bool taken = drag.Pointer(phase, x, y, modifiers);
  PumpDrag();
  return taken;
}

bool Tab::EndDrag() {
  bool ended = drag.Cancel();
  PumpDrag();
  return ended;
}

bool Tab::EscapeTakes(bool down) {
  if (down) return escapeTaken = EndDrag();
  return std::exchange(escapeTaken, false);
}

void Tab::Find(const FindArgs& f, ReplyFn reply) {
  AnswerFind();  // a newer search: the older one answers with what it had
  CefRefPtr<CefBrowserHost> host = browser->GetHost();
  if (f.text.empty()) {
    find.Stop();
    findAsk++;
    host->StopFinding(false);  // the match stays selected, as in Chrome
    return reply(OpReply::Ok({{"count", "0"}, {"active", "0"}}));
  }
  findReply = std::move(reply);
  findText = f;
  const uint64_t ask = ++findAsk, self = serial;
  std::string tab = id;
  const bool next = find.Start(f.text);
  host->Find(f.text, f.forward, false, next);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(kFindAnswerSeconds * NSEC_PER_SEC)),
                 dispatch_get_main_queue(), ^{
                   Tab* t = gManager ? gManager->Live(tab, self) : nullptr;
                   if (t && t->findAsk == ask) t->AnswerFind();
                 });
}

void Tab::OnFindResult(CefRefPtr<CefBrowser>, int count, int active, bool final) {
  switch (find.Report(count, active, final)) {
    case FindState::Then::Wait: return;
    case FindState::Then::Answer: return AnswerFind();
    case FindState::Then::Step: break;
  }
  // Next turn: never a new search from inside Chromium's report of this one.
  const uint64_t ask = findAsk, self = serial;
  std::string tab = id;
  dispatch_async(dispatch_get_main_queue(), ^{
    Tab* t = gManager ? gManager->Live(tab, self) : nullptr;
    if (t && t->findAsk == ask && t->browser) t->browser->GetHost()->Find(t->findText.text, t->findText.forward, false, true);
  });
}

void Tab::AnswerFind() {
  if (!findReply) return;
  ReplyFn r = std::exchange(findReply, nullptr);
  FindCount c = find.shown();
  r(OpReply::Ok({{"count", std::to_string(c.count)}, {"active", std::to_string(c.active)}}));
}

// Builds an NSEvent from a validated description (input_policy.h) and delivers it to Chromium's view the way NSWindow
// would, without going through NSWindow or NSApp sendEvent: (that would try to activate this app on a click).
void Tab::Replay(const StringMap& a, OpReply* r) {
  NSView* web = WebView();
  if (!web) {
    *r = OpReply::Error(kCodeInvalidRequest, "no web view");
    return;
  }
  const std::string* tp = Arg(a, "type");
  std::string type = tp ? *tp : "";
  // Parsed only for key/text: a refused type never pays the JSON parse.
  auto parseCalls = [&](NSArray** out) -> bool {
    *out = nil;
    const std::string* c = Arg(a, "calls");
    if (!c) return true;
    if (c->size() > kMaxCalls * (kMaxCallText + 64)) {
      *r = OpReply::Error(kCodeInvalidRequest, "calls too large");
      return false;
    }
    *out = JArr([NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:c->data() length:c->size()]
                                                options:0
                                                  error:nil]);
    if (!*out) {
      *r = OpReply::Error(kCodeInvalidRequest, "calls must be a JSON array");
      return false;
    }
    return true;
  };
  NSArray* calls = nil;
  if (type == "text" || type == "key") Typed();
  if (type == "text") {
    if (!parseCalls(&calls)) return;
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
  // Pane-local points with a top-left origin; the web view fills the window's content view.
  PBHShadowWindow* win = window;
  NSSize size = win.contentView.bounds.size;
  NSTimeInterval ts = NSProcessInfo.processInfo.systemUptime;
  NSInteger wn = win.windowNumber;
  @try {
    if (type == "key") {
      if (!parseCalls(&calls)) return;
      std::optional<KeyDesc> k = ParseKey(a);
      if (!k) {
        *r = OpReply::Error(kCodeInvalidRequest, "invalid key description");
        return;
      }
      if (k->code == 53 && EscapeTakes(k->down)) return;
      if (ModifierKeyBit(k->code)) {
        // A modifier alone (#373): Chromium reads a flagsChanged event as its key's down while its flag is set.
        NSEvent* e = [NSEvent keyEventWithType:NSEventTypeFlagsChanged location:NSZeroPoint modifierFlags:Flags(k->mods)
                                     timestamp:ts windowNumber:wn context:nil characters:@"" charactersIgnoringModifiers:@""
                                     isARepeat:NO keyCode:k->code];
        if (!e) {
          *r = OpReply::Error(kCodeInvalidRequest, "key event not built");
          return;
        }
        if (win.firstResponder != web) [win makeFirstResponder:web];
        [web flagsChanged:e];
        return;
      }
      NSEvent* e = [NSEvent keyEventWithType:k->down ? NSEventTypeKeyDown : NSEventTypeKeyUp location:NSZeroPoint
                               modifierFlags:KeyFlags(k->mods, k->code) timestamp:ts windowNumber:wn context:nil
                                  characters:NS(k->chars) charactersIgnoringModifiers:NS(k->charsIgnoring)
                                   isARepeat:k->repeat keyCode:k->code];
      if (!e) {
        *r = OpReply::Error(kCodeInvalidRequest, "key event not built");
        return;
      }
      if (win.firstResponder != web) [win makeFirstResponder:web];
      if (!k->down) {
        [web keyUp:e];
      } else if (k->mods & 8) {
        // The viewer's calls (⌘-arrows, ⌘⌫: editing commands no menu here could name) run inside this key too.
        gPendingCalls = calls.count <= kMaxCalls ? calls : nil;
        if (![web performKeyEquivalent:e]) [web keyDown:e];
        gPendingCalls = nil;
        if (calls.count) PushTextState((NSView<NSTextInputClient>*)web);
      } else {
        gPendingCalls = calls.count <= kMaxCalls ? calls : nil;
        [web keyDown:e];
        gPendingCalls = nil;
        PushTextState((NSView<NSTextInputClient>*)web);
      }
      return;
    }
    if (type == "mouse") {
      std::optional<MouseDesc> m = ParseMouse(a, size.width, size.height);
      if (!m) {
        *r = OpReply::Error(kCodeInvalidRequest, "invalid mouse description");
        return;
      }
      if (m->phase == MousePhase::Move) EndDrag();  // no button is held any more
      if (m->button == MouseButton::Left && m->phase != MousePhase::Move) {
        const double factor = std::pow(1.2, browser->GetHost()->GetZoomLevel());
        DragPhase phase = m->phase == MousePhase::Down ? DragPhase::Down
                          : m->phase == MousePhase::Up ? DragPhase::Up
                                                       : DragPhase::Move;
        if (DragTakes(phase, m->x / factor, m->y / factor, CdpModifiers(static_cast<int>(m->mods)))) return;
      }
      NSPoint loc = NSMakePoint(m->x, size.height - m->y);
      NSEventType et = MouseType(m->phase, m->button);
      BOOL move = m->phase == MousePhase::Move;
      static NSInteger eventNumber;
      NSEvent* e = [NSEvent mouseEventWithType:et location:loc modifierFlags:Flags(m->mods) timestamp:ts windowNumber:wn
                                       context:nil eventNumber:move ? 0 : ++eventNumber
                                    clickCount:move ? 0 : m->clicks
                                      pressure:m->phase == MousePhase::Down || m->phase == MousePhase::Drag ? 1 : 0];
      if (m->button == MouseButton::Other && !move) e = MiddleMouseEvent(et, m->mods, m->clicks, win, loc) ?: e;
      NSView* target = web;
      if (m->phase == MousePhase::Down) {
        NSView* hit = [win.contentView hitTest:loc];
        mouseTarget = hit ?: web;
        if (win.firstResponder != web) [win makeFirstResponder:web];
      }
      if (!move && mouseTarget) target = mouseTarget;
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
        default: {
          CefMouseEvent me;
          me.x = static_cast<int>(std::lround(m->x));
          me.y = static_cast<int>(std::lround(m->y));
          // CEF's SendMouseMoveEvent (not NSEvent mouseMoved:) is what reaches the renderer; measured: a replayed
          // [RenderWidgetHostViewCocoa mouseMoved:] never produced a page mousemove or a cursor event.
          me.modifiers = ((m->mods & 1) ? EVENTFLAG_SHIFT_DOWN : 0) | ((m->mods & 2) ? EVENTFLAG_CONTROL_DOWN : 0) |
                         ((m->mods & 4) ? EVENTFLAG_ALT_DOWN : 0) | ((m->mods & 8) ? EVENTFLAG_COMMAND_DOWN : 0);
          browser->GetHost()->SendMouseMoveEvent(me, false);
          break;
        }
      }
      return;
    }
    if (type == "scroll") {
      std::optional<ScrollDesc> sd = ParseScroll(a, size.width, size.height);
      if (!sd) {
        *r = OpReply::Error(kCodeInvalidRequest, "invalid scroll description");
        return;
      }
      auto replay = [&](const ScrollDesc& d) {
        NSEvent* e = ScrollEvent(d, win, NSMakePoint(d.x, size.height - d.y));
        if (e) [web scrollWheel:e];
        return e != nil;
      };
      bool replayed = true;
      if (isInspector) {
        replayed = replay(*sd);
      } else {
        if (swipe.Swallows(sd->phase, sd->momentum)) return;  // a swiped gesture's momentum (#374)
        const SwipeReplay step = swipe.OnScroll(sd->phase, sd->momentum, sd->dx, sd->dy, gNowSeconds());
        if (step.held_dx != 0 || step.held_dy != 0) {
          ScrollDesc held = *sd;
          held.phase = ScrollPhase::Change;
          held.dx = step.held_dx;
          held.dy = step.held_dy;
          replayed = replay(held);
        }
        if (step.send) {
          sd->dx = step.dx;
          sd->dy = step.dy;
          replayed = replay(*sd) && replayed;
        }
        SendSwipe();
        ScheduleSwipe(step.nav);
      }
      if (!replayed) *r = OpReply::Error(kCodeInvalidRequest, "event not replayed");
      return;
    }
    if (type == "magnify") {
      std::optional<MagnifyDesc> md = ParseMagnify(a, size.width, size.height);
      if (!md) {
        *r = OpReply::Error(kCodeInvalidRequest, "invalid magnify description");
        return;
      }
      NSEvent* e = MagnifyEvent(*md, win, NSMakePoint(md->x, size.height - md->y));
      // Private CGEvent fields: the built event must read back as a magnify with the phase and magnification asked for,
      // else it is not delivered. AppKit reads field 113 as a float32 (measured: 0.05 -> 0.05000000074505806, exact
      // for (double)(float)m over 20k random values in range), so the expected value is m rounded to float.
      const double want = static_cast<double>(static_cast<float>(md->magnification));
      if (!e || e.type != NSEventTypeMagnify || e.phase != ExpectedPhase(md->phase) ||
          static_cast<double>(e.magnification) != want) {
        Log("tab %s: magnify not replayed (type %ld, magnification %g)", id.c_str(),
            e ? static_cast<long>(e.type) : -1L, e ? static_cast<double>(e.magnification) : 0.0);
        *r = OpReply::Error(kCodeInvalidRequest, "event not replayed");
        return;
      }
      [web magnifyWithEvent:e];
      return;
    }
  } @catch (NSException* e) {
    // Belt and braces: nothing the owner sends may take the host down.
    Log("tab %s: input dropped, %s: %s", id.c_str(), e.name.UTF8String, e.reason.UTF8String ?: "");
    *r = OpReply::Error(kCodeInvalidRequest, "event not replayed");
    return;
  }
  *r = OpReply::Error(kCodeInvalidRequest, "type must be key, mouse, scroll, magnify, text or focus");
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

// select_hook.h handler: a tab window's <select> popup goes to its viewer; any other view is declined.
bool RunSelectPopup(NSView* view, NSMenu* menu, id runner, NSRect bounds, int selected, double font_size) {
  Tab* t = gManager ? gManager->TabForWindow(view.window) : nullptr;
  if (!t) Log("select popup outside a tab window declined");
  return t && t->RunSelect(view, menu, runner, bounds, selected, font_size);
}

// select_hook.h ended handler: after every hold (answered ones are already gone; ViewGone/Overdue/refused-start ones are
// dropped and reported here).
void SelectPopupEnded(id runner, HoldExit) {
  if (gManager) gManager->ForgetSelect(runner);
}

// window_guard.h seams: tab windows pass; everything else ordered in is foreign.
bool IsHostTabWindow(NSWindow* window) { return [window isKindOfClass:PBHShadowWindow.class]; }

NSPoint ParkedOriginFor(NSSize size) {
  return gManager ? gManager->Parked(size.width, size.height) : NSMakePoint(-100000, -100000);
}

}  // namespace

// Swipe hooks (#374, main thread): the renderer's answers for the page tab whose window holds the view.
void SwipeAcked(NSView* web, bool consumed) {
  if (Tab* t = gManager ? gManager->PageTabFor(web) : nullptr) t->swipe.OnGestureAck(consumed);
}

void SwipeOverscrolled(NSView* web, double acc_x, double acc_y, int behavior_x) {
  if (Tab* t = gManager ? gManager->PageTabFor(web) : nullptr) {
    t->ScheduleSwipe(t->swipe.OnOverscroll(acc_x, acc_y, behavior_x, gNowSeconds()));
    t->SendSwipe();
  }
}

std::unique_ptr<TabManager> MakeTabManager(EventSink* sink, double native_timeout, MediaSink* media) {
  return std::make_unique<TabManagerImpl>(sink, native_timeout, media);
}

}  // namespace pbh
