#import "window_guard.h"

#import <objc/runtime.h>

#include <cstdint>
#include <set>
#include <string>

#include "log.h"
#include "native_ui.h"

namespace pbh {
namespace {
IsTabWindow gIsTab = nullptr;
ParkOrigin gPark = nullptr;
size_t gSuppressed = 0;
bool gInstalled = false;
std::set<std::string> gLogged;  // one log line per class
void (*gOrder)(id, SEL, NSWindowOrderingMode, NSInteger) = nullptr;
void (*gSetAlpha)(id, SEL, CGFloat) = nullptr;
char gGuardedKey;  // associated object: this window is guarded, its alpha stays 0

bool Guarded(NSWindow* w) { return objc_getAssociatedObject(w, &gGuardedKey) != nil; }

// -[NSWindow setAlphaValue:]: a guarded window stays at 0 whatever Chromium sets later (a fade-in, a re-show).
void SetAlpha(id self_, SEL cmd, CGFloat alpha) { gSetAlpha(self_, cmd, Guarded(self_) ? 0 : alpha); }

// Seconds after the Escape before a popup still ordered in is ordered out (Step 3a: 6/6 still in at 100 ms, out by 1 s).
constexpr int64_t kPopupOrderOutDelayMs = 100;

bool IsPopup(NSWindow* w) { return ForeignWindowEndFor(class_getName(w.class)) == ForeignWindowEnd::EscapePopup; }

void Hide(NSWindow* w) {
  objc_setAssociatedObject(w, &gGuardedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  w.alphaValue = 0;
  w.ignoresMouseEvents = YES;
  w.sharingType = NSWindowSharingNone;
  w.excludedFromWindowsMenu = YES;
  [w setAccessibilityElement:NO];
  // A popup's frame is reset by Chromium right after (measured): parking it is pointless; alpha 0 + sharing none hold.
  if (!IsPopup(w)) [w setFrameOrigin:gPark(w.frame.size)];
}

// Escape to the popup's web view (Chromium closes the chooser, nothing chosen), then orderOut once it had the time to
// close on its own; anything else: orderOut.
void End(NSWindow* w) {
  NSView* web = w.contentView.subviews.firstObject;
  if (IsPopup(w) && web) {
    for (NSEventType type : {NSEventTypeKeyDown, NSEventTypeKeyUp}) {
      NSEvent* e = [NSEvent keyEventWithType:type location:NSZeroPoint modifierFlags:0
                                   timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber
                                     context:nil characters:@"\x1b" charactersIgnoringModifiers:@"\x1b" isARepeat:NO keyCode:53];
      if (type == NSEventTypeKeyDown) [web keyDown:e];
      else [web keyUp:e];
    }
    __weak NSWindow* weak = w;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kPopupOrderOutDelayMs * static_cast<int64_t>(NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
                     NSWindow* s = weak;
                     if (s && s.visible) [s orderOut:nil];
                   });
    return;
  }
  [w orderOut:nil];
}

void Ordered(id self_, SEL cmd, NSWindowOrderingMode place, NSInteger other) {
  NSWindow* w = self_;
  bool foreign = place != NSWindowOut && !gIsTab(w);
  if (foreign) {
    Hide(w);
    gSuppressed++;
    if (gLogged.insert(class_getName(w.class)).second) {
      Log("foreign window %s (level %ld) hidden and ended (logged once per class)", class_getName(w.class),
          static_cast<long>(w.level));
    }
  }
  gOrder(self_, cmd, place, other);
  if (!foreign) return;
  __weak NSWindow* weak = w;
  dispatch_async(dispatch_get_main_queue(), ^{
    NSWindow* s = weak;
    if (s && s.visible) End(s);
  });
}

// -[NSView beginDraggingSessionWithItems:event:source:]: never from this app. It is never active, so a system drag
// doesn't follow the pointer and leaves its picture on the screen until the host quits. Page drags don't get here
// (page_drag.h); one that does is refused (telling its source it ended trips a CHECK in Chromium).
NSDraggingSession* BeginDrag(id view, SEL, NSArray<NSDraggingItem*>*, NSEvent*, id<NSDraggingSource>) {
  Log("system drag from %s refused", class_getName([view class]));
  return nil;
}
}  // namespace

bool InstallWindowGuard(IsTabWindow is_tab, ParkOrigin park) {
  if (gInstalled) return true;
  gIsTab = is_tab;
  gPark = park;
  Method m = class_getInstanceMethod(NSWindow.class, @selector(orderWindow:relativeTo:));
  gOrder = reinterpret_cast<void (*)(id, SEL, NSWindowOrderingMode, NSInteger)>(method_getImplementation(m));
  method_setImplementation(m, reinterpret_cast<IMP>(&Ordered));
  Method a = class_getInstanceMethod(NSWindow.class, @selector(setAlphaValue:));
  gSetAlpha = reinterpret_cast<void (*)(id, SEL, CGFloat)>(method_getImplementation(a));
  method_setImplementation(a, reinterpret_cast<IMP>(&SetAlpha));
  Method d = class_getInstanceMethod(NSView.class, @selector(beginDraggingSessionWithItems:event:source:));
  method_setImplementation(d, reinterpret_cast<IMP>(&BeginDrag));
  gInstalled = true;
  Log("window guard installed");
  return true;
}

size_t WindowsSuppressed() { return gSuppressed; }

}  // namespace pbh
