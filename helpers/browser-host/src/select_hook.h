// <select> popups (#344). Windowed Alloy has no CEF hook for them, so the private WebMenuRunner's
// runMenuInView:withBounds:initialIndex: is replaced (once, at the first tab; CEF is pinned and drive_host.py /
// RealBrowserHostTests fail when it stops engaging). The replacement never shows the menu. Chromium reads the choice
// when that call returns (spike #344: returning at once cancels the popup), so a popup the handler takes is HELD: the
// hook spins a nested run loop (default mode, 50 ms slices, back after each source) that keeps pumping the main thread
// (ops, cdp, timers, other tabs, signal sources; measured: hello 0.000 s, screencast 53 fps while held) until
// SelectEnd / SelectEndAll, the popup's view leaving its window, or `limit` seconds; then it applies the chosen item
// through its own action and returns. One hold per host (native_ui.h: the broker refuses a second holding request,
// SelectHold is this file's own guard). Runtime calls only; the rules live in native_ui.h.
#pragma once

#import <AppKit/AppKit.h>

#include "native_ui.h"

namespace pbh {

// true: taken, held until SelectEnd(runner, …) (or another exit); false: declined, the hook returns at once = nothing
// chosen (no viewer, not a tab window, a hold already open, dropped event).
using SelectHandler = bool (*)(NSView* view, NSMenu* menu, id runner, NSRect bounds, int selected, double font_size);
// After every hold, whatever ended it (also after SelectEnd): drops a request still open for `runner`.
using SelectEnded = void (*)(id runner, HoldExit why);

// Once. limit: seconds a hold lasts at most (broker timeout + kHoldGrace; the broker's timer normally ends it first).
// false (logged loudly, native_ui.h ClassifySelectHook): `_menu` missing or not an object = the method is still
// replaced and every popup returns at once, nothing chosen (policy only); WebMenuRunner or its run method missing =
// nothing installed.
bool InstallSelectHook(SelectHandler handler, SelectEnded ended, double limit);
bool SelectHookInstalled();  // the full hook (policy-only and not-installed: false)
bool SelectHeld();
// Ends the hold of `runner`: item `index` is applied through its own action right before the hook returns (-1, out of
// range, disabled: nothing). Not the held runner, or already ended: ignored.
void SelectEnd(id runner, int index);
// Quit: ends any hold, nothing chosen.
void SelectEndAll();

}  // namespace pbh
