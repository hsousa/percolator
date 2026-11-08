// A tab's window (spike #315): never shown (alpha 0, ignores the mouse, ordered back only), never really key or main.
// Hidden from accessibility (#344): no AX element, no AX children.
// It reports itself key only while `spoofKey` is set (a viewer's pane is focused), so Chromium draws a caret and
// treats the page as active; with the Prohibited activation policy no real key change can disturb that.
// tab.mm creates one borderless window per tab: alpha 0, ignoresMouseEvents, no shadow, not opaque,
// sharingType none, transient + ignores-cycle collection behaviour.
#pragma once

#import <AppKit/AppKit.h>

@interface PBHShadowWindow : NSWindow
@property BOOL spoofKey;
@end
