#import "shadow_window.h"

@implementation PBHShadowWindow
- (BOOL)canBecomeKeyWindow {
  return NO;
}
- (BOOL)canBecomeMainWindow {
  return NO;
}
- (BOOL)isKeyWindow {
  return self.spoofKey;
}
- (void)makeKeyWindow {
}
- (void)makeKeyAndOrderFront:(id)sender {
  [self orderBack:sender];
}
- (void)orderFront:(id)sender {
  [self orderBack:sender];
}
- (void)orderFrontRegardless {
  [self orderBack:nil];
}
- (BOOL)isAccessibilityElement {
  return NO;
}
- (NSArray*)accessibilityChildren {
  return @[];
}
@end
