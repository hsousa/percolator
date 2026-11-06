// Lists the on-screen windows of processes named PercolatorCEFHost (#315):
// the bench uses it to prove a JS dialog never became a native window.
// Window bounds and owners only (no window titles or pixels, so no screen
// recording permission is needed).
// Build: clang -fobjc-arc -O2 -framework Foundation -framework CoreGraphics tools/onscreen.m -o out/onscreen
// Output: {"onscreen":n,"windows":[{"pid":…,"layer":…,"bounds":[x,y,w,h]}]}
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

int main(void) {
  @autoreleasepool {
    NSArray *all = (__bridge_transfer NSArray *)CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
    NSMutableArray *mine = [NSMutableArray array];
    for (NSDictionary *w in all) {
      if (![w[(__bridge NSString *)kCGWindowOwnerName] isEqual:@"PercolatorCEFHost"]) continue;
      NSDictionary *b = w[(__bridge NSString *)kCGWindowBounds];
      [mine addObject:@{
        @"pid" : w[(__bridge NSString *)kCGWindowOwnerPID] ?: @0,
        @"layer" : w[(__bridge NSString *)kCGWindowLayer] ?: @0,
        @"bounds" : @[ b[@"X"] ?: @0, b[@"Y"] ?: @0, b[@"Width"] ?: @0, b[@"Height"] ?: @0 ],
      }];
    }
    NSData *d = [NSJSONSerialization dataWithJSONObject:@{@"onscreen" : @(mine.count), @"windows" : mine} options:0 error:nil];
    fwrite(d.bytes, 1, d.length, stdout);
    fputc('\n', stdout);
  }
  return 0;
}
