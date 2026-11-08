#import "select_hook.h"

#import <objc/runtime.h>

#include <chrono>
#include <cstdint>
#include <cstring>

#include "log.h"

namespace pbh {
namespace {
SelectHandler gHandler = nullptr;
SelectEnded gEnded = nullptr;
double gLimit = kNativeDeadline + kHoldGrace;
bool gInstalled = false;
bool gPolicyLogged = false;
Ivar gMenuIvar = nullptr;
Ivar gFontIvar = nullptr;
SelectHold gHold;

uintptr_t Key(id runner) { return reinterpret_cast<uintptr_t>((__bridge void*)runner); }

// Monotonic seconds (the hold's start and checks; same clock family as the broker's gNowSeconds).
double Now() { return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count(); }

void LogPolicyOnce(const char* why) {
  if (gPolicyLogged) return;
  gPolicyLogged = true;
  Log("select popup answered by policy (%s, nothing chosen); logged once", why);
}

// The spike's measured choice path: the item's action (menuItemSelected:) records the index in the runner; Chromium
// reads it when runMenuInView returns.
void Apply(NSMenu* menu, int index) {
  if (!menu || index < 0 || index >= menu.numberOfItems) return;
  NSMenuItem* item = [menu itemAtIndex:index];
  if (item.enabled && item.action) [NSApp sendAction:item.action to:item.target from:item];
}
}  // namespace

bool InstallSelectHook(SelectHandler handler, SelectEnded ended, double limit) {
  if (gInstalled) return true;
  Class runner = NSClassFromString(@"WebMenuRunner");
  SEL run = NSSelectorFromString(@"runMenuInView:withBounds:initialIndex:");
  Method method = runner ? class_getInstanceMethod(runner, run) : nullptr;
  Ivar menuIvar = runner ? class_getInstanceVariable(runner, "_menu") : nullptr;
  SelectHookMode mode = ClassifySelectHook(runner != nil, method != nullptr, menuIvar ? ivar_getTypeEncoding(menuIvar) : nullptr);
  if (mode == SelectHookMode::NotInstalled) {
    Log("select hook NOT installed (WebMenuRunner %s, runMenuInView %s): <select> popups are not intercepted",
        runner ? "found" : "missing", method ? "found" : "missing");
    return false;
  }
  // Policy only: the method is still replaced (Chromium's NSMenu never runs), every popup returns at once.
  gMenuIvar = mode == SelectHookMode::Full ? menuIvar : nullptr;
  Ivar font = class_getInstanceVariable(runner, "_fontSize");
  gFontIvar = font && std::strcmp(ivar_getTypeEncoding(font), @encode(CGFloat)) == 0 ? font : nullptr;
  gHandler = handler;
  gEnded = ended;
  gLimit = limit;
  IMP imp = imp_implementationWithBlock(^(id self_, NSView* view, NSRect bounds, int index) {
    if (!gMenuIvar) return LogPolicyOnce("_menu ivar missing or not an object");
    id ivar = object_getIvar(self_, gMenuIvar);
    NSMenu* menu = [ivar isKindOfClass:NSMenu.class] ? ivar : nil;
    double size = 0;
    if (gFontIvar) size = *reinterpret_cast<CGFloat*>(static_cast<char*>((__bridge void*)self_) + ivar_getOffset(gFontIvar));
    // Never Chromium's own popup. Declined: return now = the renderer cancels the popup, nothing chosen (measured).
    if (!menu || !gHandler(view, menu, self_, bounds, index, size)) return LogPolicyOnce(menu ? "declined" : "no menu");
    if (!gHold.Start(Key(self_), Now(), gLimit)) {
      // The broker refuses a second holding request before the handler takes it; reaching this means they disagree.
      Log("select hook: nested hold refused (broker out of sync), nothing chosen");
      gEnded(self_, HoldExit::Cancelled);
      return;
    }
    HoldExit exit = HoldExit::Spin;
    while ((exit = gHold.Check(Now(), view.window != nil)) == HoldExit::Spin) {
      // = CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, true): back after one source (an op that ended the hold),
      // else after 50 ms. Main-queue blocks, NSTimers and CEF work run inside it.
      [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    int choice = gHold.choice();
    gHold.Finish();
    if (exit == HoldExit::Chosen) Apply(menu, choice);
    Log("select hold ended: %s", HoldExitName(exit));
    gEnded(self_, exit);
  });
  method_setImplementation(method, imp);
  gInstalled = mode == SelectHookMode::Full;
  if (gInstalled) {
    Log("select hook installed (font ivar %s, hold limit %.0f s)", gFontIvar ? "found" : "missing", limit);
  } else {
    Log("select hook installed POLICY ONLY (WebMenuRunner _menu %s): every <select> popup chooses nothing",
        menuIvar ? "not an object" : "missing");
  }
  return gInstalled;
}

bool SelectHookInstalled() { return gInstalled; }
bool SelectHeld() { return gHold.held(); }

void SelectEnd(id runner, int index) {
  if (runner) gHold.End(Key(runner), index);
}

void SelectEndAll() { gHold.EndAll(); }

}  // namespace pbh
