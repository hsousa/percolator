// Spike: can one process display a layer tree owned by another process?
//   probe source         # prints a CAContext id, animates a layer in it
//   probe viewer <id>    # opens a window showing that context via CALayerHost
// Build: clang -mmacosx-version-min=27.0 -fobjc-arc -framework AppKit -framework QuartzCore -o out/probe layerprobe/probe.m
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>

@interface CAContext : NSObject
+ (instancetype)contextWithCGSConnection:(uint32_t)cid options:(NSDictionary *)opts;
@property(readonly) uint32_t contextId;
@property(retain) CALayer *layer;
@end
extern uint32_t CGSMainConnectionID(void);

static CAContext *ctx;

static void source(void) {
  ctx = [CAContext contextWithCGSConnection:CGSMainConnectionID() options:@{}];
  CALayer *root = [CALayer layer];
  root.frame = CGRectMake(0, 0, 400, 300);
  root.backgroundColor = NSColor.systemTealColor.CGColor;
  CALayer *box = [CALayer layer];
  box.frame = CGRectMake(150, 100, 100, 100);
  box.backgroundColor = NSColor.systemOrangeColor.CGColor;
  [root addSublayer:box];
  CABasicAnimation *spin = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
  spin.toValue = @(M_PI * 2);
  spin.duration = 2;
  spin.repeatCount = HUGE_VALF;
  [box addAnimation:spin forKey:@"spin"];
  ctx.layer = root;
  printf("%u\n", ctx.contextId);
  fflush(stdout);
}

static void viewer(uint32_t cid) {
  NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(200, 200, 400, 300)
                                            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                              backing:NSBackingStoreBuffered defer:NO];
  w.title = @"CALayerHost probe";
  NSView *v = w.contentView;
  v.wantsLayer = YES;
  // CALayerHost is private: resolve the class and set contextId by KVC.
  Class cls = NSClassFromString(@"CALayerHost");
  if (!cls) {
    fprintf(stderr, "CALayerHost class not found\n");
    exit(1);
  }
  CALayer *h = [cls layer];
  [h setValue:@(cid) forKey:@"contextId"];
  h.frame = v.bounds;
  [v.layer addSublayer:h];
  [w makeKeyAndOrderFront:nil];
  NSNumber *back = [h valueForKey:@"contextId"];
  printf("window %ld contextId %u\n", (long)w.windowNumber, back.unsignedIntValue);
  fflush(stdout);
}

int main(int argc, char **argv) {
  @autoreleasepool {
    NSApplication *app = NSApplication.sharedApplication;
    if (argc >= 2 && !strcmp(argv[1], "source")) {
      app.activationPolicy = NSApplicationActivationPolicyAccessory;
      source();
      // PCEF_PROBE_EXIT_AFTER=<seconds> makes the source exit by itself (non-visual checks).
      const char *t = getenv("PCEF_PROBE_EXIT_AFTER");
      if (t) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(atof(t) * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ exit(0); });
      }
    } else if (argc >= 3 && !strcmp(argv[1], "viewer")) {
      app.activationPolicy = NSApplicationActivationPolicyRegular;
      viewer((uint32_t)strtoul(argv[2], NULL, 10));
      [app activateIgnoringOtherApps:YES];
    } else {
      fprintf(stderr, "usage: probe source | probe viewer <context-id>\n");
      return 2;
    }
    [app run];
  }
}
