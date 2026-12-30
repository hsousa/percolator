#import "page_surface.h"

#import <objc/runtime.h>

#include "log.h"

// Private QuartzCore, as Chromium uses it: a layer tree other processes can host by id (CALayerHost).
@interface CAContext : NSObject
+ (instancetype)remoteContextWithOptions:(NSDictionary*)options;
@property(readonly) uint32_t contextId;
@property(strong) CALayer* layer;
@end

@interface CALayer (PBHContentsChanged)
- (void)setContentsChanged;  // the same IOSurface has new pixels
@end

namespace pbh {
namespace {

SurfaceShown gShown = nullptr;
bool gShowing = false;  // PBHPageSurface is changing its own layer

bool HasSurface(CALayer* layer) {
  id c = layer.contents;
  return c && CFGetTypeID((__bridge CFTypeRef)c) == IOSurfaceGetTypeID();
}

void Changed(CALayer* layer) {
  if (gShowing || !NSThread.isMainThread || !HasSurface(layer)) return;
  gShown(layer);
}

}  // namespace

bool InstallSurfaceHook(SurfaceShown shown) {
  if (gShown) return true;
  Method set = class_getInstanceMethod(CALayer.class, @selector(setContents:));
  Method changed = class_getInstanceMethod(CALayer.class, @selector(setContentsChanged));
  if (!set || !changed) {
    Log("surface hook NOT installed (setContents %s, setContentsChanged %s)", set ? "found" : "missing", changed ? "found" : "missing");
    return false;
  }
  gShown = shown;
  auto old_set = reinterpret_cast<void (*)(id, SEL, id)>(method_getImplementation(set));
  auto old_changed = reinterpret_cast<void (*)(id, SEL)>(method_getImplementation(changed));
  method_setImplementation(set, imp_implementationWithBlock(^(CALayer* layer, id contents) {
                             old_set(layer, @selector(setContents:), contents);
                             if (contents) Changed(layer);
                           }));
  method_setImplementation(changed, imp_implementationWithBlock(^(CALayer* layer) {
                             old_changed(layer, @selector(setContentsChanged));
                             Changed(layer);
                           }));
  return true;
}

CALayer* FindSurfaceLayer(CALayer* root) {
  if (!root) return nil;
  if (HasSurface(root)) return root;
  for (CALayer* s in root.sublayers.reverseObjectEnumerator) {
    if (CALayer* found = FindSurfaceLayer(s)) return found;
  }
  return nil;
}

NSWindow* WindowOfLayer(CALayer* layer) {
  for (CALayer* l = layer; l; l = l.superlayer) {
    id delegate = l.delegate;
    if ([delegate isKindOfClass:NSView.class]) return static_cast<NSView*>(delegate).window;
  }
  return nil;
}

}  // namespace pbh

@implementation PBHPageSurface {
  CAContext* context_;
  CALayer* page_;
}

- (uint32_t)contextId {
  return context_.contextId;
}

- (CGSize)size {
  return page_.bounds.size;
}

- (void)show:(CALayer*)layer scale:(CGFloat)scale {
  if (scale <= 0 || !pbh::HasSurface(layer)) return;
  _source = layer;
  pbh::gShowing = true;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  if (!context_) {
    page_ = [CALayer layer];
    page_.anchorPoint = CGPointZero;
    CALayer* root = [CALayer layer];
    root.anchorPoint = CGPointZero;
    // The viewer hosts it in a flipped container, as it did Chromium's own context (whose root is flipped too): unflipped,
    // the page is drawn outside the container.
    root.geometryFlipped = YES;
    [root addSublayer:page_];
    context_ = [NSClassFromString(@"CAContext") remoteContextWithOptions:@{}];
    if (!context_) pbh::Log("no CAContext: the page can't be shown on this Mac");
    context_.layer = root;
  }
  IOSurfaceRef io = (__bridge IOSurfaceRef)layer.contents;
  page_.bounds = CGRectMake(0, 0, static_cast<CGFloat>(IOSurfaceGetWidth(io)) / scale, static_cast<CGFloat>(IOSurfaceGetHeight(io)) / scale);
  page_.contentsScale = scale;
  if (page_.contents == layer.contents) {
    [page_ setContentsChanged];
  } else {
    page_.contents = layer.contents;
  }
  [CATransaction commit];
  pbh::gShowing = false;
}

- (void)dealloc {
  context_.layer = nil;
}

@end
