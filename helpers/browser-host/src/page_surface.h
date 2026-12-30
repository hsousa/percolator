// What a page shows (#325, ADR 0072): Chromium's GPU process hands this process one IOSurface per frame (helper.cc) and
// Chromium makes it the contents of a layer in the tab's window. PBHPageSurface shows the same surface in a CAContext of
// the host's own, which the Mac app hosts. Main thread only. AppKit + QuartzCore, no CEF.
#pragma once
#import <AppKit/AppKit.h>
#import <IOSurface/IOSurface.h>
#import <QuartzCore/QuartzCore.h>

namespace pbh {

// Called when a layer of this process got an IOSurface (or new pixels in the one it has), Chromium's own change made first.
// The layer may not be in a window yet.
using SurfaceShown = void (*)(CALayer* layer);
// Once. false = QuartzCore's method is missing (logged): the pages' surfaces are then only seen when polled.
bool InstallSurfaceHook(SurfaceShown shown);

// The layer under `root` that holds a page's surface, nil = none.
CALayer* FindSurfaceLayer(CALayer* root);
// The window `layer` is in, nil = none.
NSWindow* WindowOfLayer(CALayer* layer);

}  // namespace pbh

@interface PBHPageSurface : NSObject
// 0 until the first surface: a viewer never hosts an empty context.
@property(nonatomic, readonly) uint32_t contextId;
// The layer shown last (weak).
@property(nonatomic, readonly, weak) CALayer* source;
// The page's size in points.
@property(nonatomic, readonly) CGSize size;
// Shows `layer`'s surface as it is now, in the transaction Chromium is changing its own layer in. `scale`: the window's
// backing scale. The size comes from the surface: Chromium sets the layer's own size and scale only after its contents, and
// a still page gets no later frame.
- (void)show:(CALayer*)layer scale:(CGFloat)scale;
@end
