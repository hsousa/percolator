// CEF spike host (#315).
//
// Chromium (CEF, windowed Alloy runtime) runs in real NSWindows owned by this
// process, one per tab. Each window is borderless, fully transparent and
// ignores the mouse, so nothing shows on screen and focus is never taken.
// What a viewer shows is Chromium's own GPU-process CAContext: Chromium
// already displays it in our window through a CALayerHost, so the host walks
// the window's layer tree, reads that layer's context id and hands it out.
//
// Protocol: newline-delimited JSON over a Unix socket (one client at a time).
//   in:  {"t":"create","url":…,"w":…,"h":…}   new tab (becomes current)
//        {"t":"geom","w":…,"h":…[,"x":…,"y":…,"wid":…]}  resize current tab
//        {"t":"nav","url":…}                  load a URL in the current tab
//        {"t":"eval","js":…}                  run JS in the current tab
//        {"t":"input","d":<base64 CGEvent>,"x":…,"y":…[,"calls":[…]][,"sent":ms]}
//                                             viewer event, pane-local point
//                                             (top-left origin); calls = the
//                                             viewer's recorded text input
//                                             calls for a keyDown
//        {"t":"text","calls":[…]}             text input calls outside a key
//                                             press (IME candidate click, …)
//        {"t":"focus","on":bool}              pane focused in a key window
//        {"t":"cdp","m":{"id":n,"method":…[,"params":{…}][,"sessionId":…]}}
//                                             DevTools call on the current tab
//                                             (in-process, no debugging port);
//                                             allowlisted, no sessionId (see
//                                             cdpRefusal); the screencast
//                                             methods are the host's own
//        {"t":"cast","on":bool[,"maxw":n,"maxh":n][,"label":…]}
//                                             screencast → H.264 for the
//                                             current tab, limited to
//                                             maxw x maxh pixels (1…4096 a
//                                             side, scaled into 4096x2304 area)
//        {"t":"keyframe"}                     next encoded frame is a keyframe
//   call: {"op":"insert","s","r":[loc|-1,len]} | {"op":"mark","s","sel","r"}
//         | {"op":"unmark"} | {"op":"cmd","sel":"deleteBackward:"}
//   out: {"t":"ctx","id":…,"scale":…,"backing":…}  CAContext id (on change);
//                                              backing = window backingScaleFactor
//        {"t":"title","v":…}
//        {"t":"console","msg":…}              page lines prefixed "PCEF:"
//        {"t":"popup","url":…}                popups are cancelled, URL reported
//        {"t":"text","sel":[…],"marked":[…],"rect":[x,y,w,h]}  after each key:
//                                             selection, composition, caret
//                                             rect (screen points) for IME
//        {"t":"cursor","type":cef_cursor_type_t}
//        {"t":"unhandled","d":<base64 CGEvent>}  ⌘-key the page didn't use
//        {"t":"cdp","m":{"id":n,"result"|"error":…}}  reply, under the
//                                             client's own id
//        {"t":"cdp","m":{"method":…,"params":…}}  page events, once the client
//                                             has sent a cdp call (never
//                                             Page.screencastFrame)
//        {"t":"dialog","type":…,"message":…,"url":…,"action":…}  a JS
//                                             dialog, already answered by the
//                                             host (never shown)
//
// Screencast (screencast.mm, encoder.m): JPEG frames decoded off the main
// thread, H.264 written as Annex B to PCEF_CAST_DIR/cast-<label>.h264, a
// summary to PCEF_CAST_DIR/cast-<label>.json when the cast stops (stop, the
// client leaving, or quit), per-second stats in the log.
//
// Input: events are rebuilt as NSEvents and handed straight to Chromium's
// RenderWidgetHostViewCocoa responder methods, never through NSWindow or
// NSApp sendEvent: (that would activate this app). Scroll and gesture events
// have no public constructor: a proxy answers window/locationInWindow and
// forwards the rest to the decoded event (phases, momentum, precise deltas
// intact). Text input runs in the viewer (the active app); its recorded
// NSTextInputClient calls are replayed through a swapped inputContext.
//
// Env: PCEF_URL (initial tab), PCEF_SOCKET (socket path override),
//      PCEF_DUMP_LAYERS=1 (dump the CALayerHost's superlayer chain on change),
//      PCEF_LOG_COUNTER=1 (frame counter once a second to PCEF_COUNTER_LOG,
//      default ~/Library/Caches/percolator-spike/lock.log), PCEF_EXIT_AFTER=<s>,
//      PCEF_LOG (log file for stdout/stderr, set by the viewer),
//      PCEF_CAST_DIR (stream + summary directory; unset: nothing written),
//      PCEF_CAST_BITRATE (bits/s, default 4000000).
//
// Never activated: activation policy prohibited (LSBackgroundOnly), shadow
// windows that can't become key or come to front. No local-network traffic
// (see OnBeforeCommandLineProcessing).
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

#include <string>

#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_command_line.h"
#include "include/cef_keyboard_handler.h"
#include "include/wrapper/cef_helpers.h"
#include "include/wrapper/cef_library_loader.h"

#import "cast.h"
#import "encoder.h"

// Private QuartzCore class: shows another process's CAContext.
@interface CALayerHost : CALayer
@property uint32_t contextId;
@end

#pragma mark - Log

static CFTimeInterval gStart;

// Every line: seconds since process start, then wall-clock ms.
void hlog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
void hlog(NSString *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
  va_end(ap);
  printf("[+%.3fs %.0f] %s\n", CACurrentMediaTime() - gStart, NSDate.date.timeIntervalSince1970 * 1000.0, s.UTF8String);
  fflush(stdout);
}

static NSString *str(const CefString &s) { return [NSString stringWithUTF8String:s.ToString().c_str()] ?: @""; }

#pragma mark - Typed JSON access

// Everything read from the socket is untrusted JSON: a field of the wrong
// type must never reach a method it doesn't answer (that raises).
static NSNumber *jnum(id v) { return [v isKindOfClass:NSNumber.class] ? v : nil; }
static double jdbl(id v, double def = 0) { NSNumber *n = jnum(v); return n ? n.doubleValue : def; }
static NSString *jstr(id v) { return [v isKindOfClass:NSString.class] ? v : nil; }
static NSArray *jarr(id v) { return [v isKindOfClass:NSArray.class] ? v : nil; }

// Limits: a line longer than this without a newline drops the client; an
// event payload (base64 CGEvent bytes, a few hundred bytes in practice) or
// text call list beyond these is ignored.
static const NSUInteger kMaxLine = 1 << 20;
static const NSUInteger kMaxEventB64 = 16 << 10;
static const NSUInteger kMaxCalls = 64;
static const NSUInteger kMaxCallText = 16 << 10;
// DevTools: method/session id length; page events bigger than this aren't
// forwarded to the client (a call's own reply always is).
static const NSUInteger kMaxCDPMethod = 256;
static const size_t kMaxCDPEvent = 1 << 20;

#pragma mark - No notification center

// Chromium builds its in-process banner notification service
// (chrome/services/mac_notifications/mac_notification_service_ns.mm) at
// startup on a pool thread, whatever --disable-notifications says. That calls
// +[NSUserNotificationCenter defaultUserNotificationCenter], which registers
// the app with usernoted, and macOS then asks the user to allow notifications
// for it ("Notifications may include alerts, sounds and icon badges"). AppKit
// calls the same method from -[NSApplication _sendFinishLaunchingNotification].
// The host never posts notifications: answer nil, so nobody reaches usernoted.
static void blockNotificationCenter() {
  Class meta = object_getClass(NSClassFromString(@"NSUserNotificationCenter"));
  Method m = meta ? class_getClassMethod(meta, @selector(defaultUserNotificationCenter)) : NULL;
  if (!m) {
    hlog(@"notification center: method not found, not blocked");
    return;
  }
  method_setImplementation(m, imp_implementationWithBlock(^id(id) {
                             hlog(@"notification center: blocked defaultUserNotificationCenter (%s thread)",
                                  NSThread.isMainThread ? "main" : "pool");
                             return nil;
                           }));
}

#pragma mark - Shadow window

// Never shown (alpha 0, ignores the mouse, ordered back only). Never really
// key or main: it reports itself key only while a viewer's pane is focused
// (`focus`), so Chromium draws a caret and treats the page as active, and
// that spoofed state can't be disturbed by a real key change because there
// is none (the app can't be activated either, see main).
@interface ShadowWindow : NSWindow
@property BOOL spoofKey;
@end
@implementation ShadowWindow
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
- (BOOL)isKeyWindow { return self.spoofKey; }
- (void)makeKeyWindow {}
- (void)makeKeyAndOrderFront:(id)sender { [self orderBack:sender]; }
- (void)orderFront:(id)sender { [self orderBack:sender]; }
- (void)orderFrontRegardless { [self orderBack:nil]; }
@end

#pragma mark - Event proxy

// AppKit has no public constructor for scroll or gesture NSEvents, and one
// decoded from CGEvent bytes has no window and a screen-space location. This
// stand-in answers those from the shadow window and forwards everything else
// (phase, momentumPhase, precise deltas, magnification, CGEvent) untouched.
@interface EventProxy : NSProxy
@property(strong) NSEvent *target;
@property(weak) NSWindow *win;
@property NSPoint loc;
@end
@implementation EventProxy
- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel { return [_target methodSignatureForSelector:sel]; }
- (void)forwardInvocation:(NSInvocation *)inv { [inv invokeWithTarget:_target]; }
- (NSPoint)locationInWindow { return _loc; }
- (NSWindow *)window { return _win; }
- (NSInteger)windowNumber { return _win.windowNumber; }
- (BOOL)isKindOfClass:(Class)c { return [_target isKindOfClass:c]; }
@end

#pragma mark - Text input replay

// The host is never the active app, so the real text input system (dead keys,
// IME, Press-and-Hold) can't run here: it stalls and loses dead-key state.
// The viewer runs interpretKeyEvents itself and sends the NSTextInputClient
// calls it made with each key; this context replays them into Chromium's view
// from inside its own keyDown, where the real context would have made them.
static NSArray<NSDictionary *> *gPendingCalls;
static void pushTextState(NSView<NSTextInputClient> *web);

static NSRange rangeFrom(id v) {
  NSArray *a = jarr(v);
  NSNumber *l = a.count == 2 ? jnum(a[0]) : nil, *n = a.count == 2 ? jnum(a[1]) : nil;
  if (!l || !n || n.longLongValue < 0) return NSMakeRange(NSNotFound, 0);
  long long loc = l.longLongValue;
  return NSMakeRange(loc < 0 ? NSNotFound : (NSUInteger)loc, (NSUInteger)n.longLongValue);
}

// doCommandBySelector: from the viewer only for Cocoa's standard editing
// commands (NSStandardKeyBindingResponding); anything else is dropped, so a
// client can't make the host perform an arbitrary selector.
static BOOL allowedCommand(NSString *name) {
  static NSSet<NSString *> *ok = [NSSet setWithArray:@[
    @"insertNewline:", @"insertNewlineIgnoringFieldEditor:", @"insertLineBreak:", @"insertParagraphSeparator:",
    @"insertTab:", @"insertTabIgnoringFieldEditor:", @"insertBacktab:", @"insertContainerBreak:",
    @"insertSingleQuoteIgnoringSubstitution:", @"insertDoubleQuoteIgnoringSubstitution:",
    @"deleteBackward:", @"deleteForward:", @"deleteBackwardByDecomposingPreviousCharacter:",
    @"deleteWordBackward:", @"deleteWordForward:", @"deleteToBeginningOfLine:", @"deleteToEndOfLine:",
    @"deleteToBeginningOfParagraph:", @"deleteToEndOfParagraph:", @"deleteToMark:",
    @"moveUp:", @"moveDown:", @"moveLeft:", @"moveRight:", @"moveForward:", @"moveBackward:",
    @"moveWordLeft:", @"moveWordRight:", @"moveWordForward:", @"moveWordBackward:",
    @"moveToBeginningOfLine:", @"moveToEndOfLine:", @"moveToLeftEndOfLine:", @"moveToRightEndOfLine:",
    @"moveToBeginningOfParagraph:", @"moveToEndOfParagraph:", @"moveToBeginningOfDocument:",
    @"moveToEndOfDocument:", @"moveParagraphForwardAndModifySelection:", @"moveParagraphBackwardAndModifySelection:",
    @"moveUpAndModifySelection:", @"moveDownAndModifySelection:", @"moveLeftAndModifySelection:",
    @"moveRightAndModifySelection:", @"moveForwardAndModifySelection:", @"moveBackwardAndModifySelection:",
    @"moveWordLeftAndModifySelection:", @"moveWordRightAndModifySelection:",
    @"moveWordForwardAndModifySelection:", @"moveWordBackwardAndModifySelection:",
    @"moveToBeginningOfLineAndModifySelection:", @"moveToEndOfLineAndModifySelection:",
    @"moveToLeftEndOfLineAndModifySelection:", @"moveToRightEndOfLineAndModifySelection:",
    @"moveToBeginningOfParagraphAndModifySelection:", @"moveToEndOfParagraphAndModifySelection:",
    @"moveToBeginningOfDocumentAndModifySelection:", @"moveToEndOfDocumentAndModifySelection:",
    @"pageUp:", @"pageDown:", @"pageUpAndModifySelection:", @"pageDownAndModifySelection:",
    @"scrollPageUp:", @"scrollPageDown:", @"scrollLineUp:", @"scrollLineDown:",
    @"scrollToBeginningOfDocument:", @"scrollToEndOfDocument:", @"centerSelectionInVisibleArea:",
    @"selectAll:", @"selectLine:", @"selectParagraph:", @"selectWord:", @"selectToMark:", @"setMark:",
    @"swapWithMark:", @"transpose:", @"transposeWords:", @"capitalizeWord:", @"uppercaseWord:",
    @"lowercaseWord:", @"changeCaseOfLetter:", @"yank:", @"complete:", @"cancelOperation:", @"noop:",
    @"indent:", @"makeBaseWritingDirectionNatural:", @"makeBaseWritingDirectionLeftToRight:",
    @"makeBaseWritingDirectionRightToLeft:", @"makeTextWritingDirectionNatural:",
    @"makeTextWritingDirectionLeftToRight:", @"makeTextWritingDirectionRightToLeft:",
    @"quickLookPreviewItems:",
  ]];
  return name && [ok containsObject:name];
}

static void applyCalls(NSView<NSTextInputClient> *web, id list) {
  NSArray *calls = jarr(list);
  if (!web || !calls) return;
  if (calls.count > kMaxCalls) {
    hlog(@"text: %lu calls, over the limit, dropped", (unsigned long)calls.count);
    return;
  }
  for (id item in calls) {
    if (![item isKindOfClass:NSDictionary.class]) continue;
    NSDictionary *c = item;
    NSString *k = jstr(c[@"op"]);
    NSString *s = jstr(c[@"s"]) ?: @"";
    if (s.length > kMaxCallText) continue;
    if ([k isEqualToString:@"insert"] && [web respondsToSelector:@selector(insertText:replacementRange:)]) {
      [web insertText:s replacementRange:rangeFrom(c[@"r"])];
    } else if ([k isEqualToString:@"mark"] &&
               [web respondsToSelector:@selector(setMarkedText:selectedRange:replacementRange:)]) {
      [web setMarkedText:s selectedRange:rangeFrom(c[@"sel"]) replacementRange:rangeFrom(c[@"r"])];
    } else if ([k isEqualToString:@"unmark"] && [web respondsToSelector:@selector(unmarkText)]) {
      [web unmarkText];
    } else if ([k isEqualToString:@"cmd"]) {
      NSString *sel = jstr(c[@"sel"]);
      if (!allowedCommand(sel)) {
        hlog(@"text: command %@ not allowed, dropped", sel ?: @"(none)");
        continue;
      }
      if ([web respondsToSelector:@selector(doCommandBySelector:)]) [web doCommandBySelector:NSSelectorFromString(sel)];
    }
  }
}

@interface ReplayInputContext : NSTextInputContext
@end
@implementation ReplayInputContext
- (BOOL)handleEvent:(NSEvent *)event {
  NSArray *calls = gPendingCalls;
  gPendingCalls = nil;
  if (!calls.count) return NO;  // no text: Chromium handles the key raw
  applyCalls((NSView<NSTextInputClient> *)self.client, calls);
  return YES;
}
- (void)activate {}
- (void)deactivate {}
- (void)discardMarkedText {}
- (void)invalidateCharacterCoordinates { pushTextState((NSView<NSTextInputClient> *)self.client); }
@end

static id replayInputContext(id self, SEL) {
  static char key;
  ReplayInputContext *c = objc_getAssociatedObject(self, &key);
  if (!c) {
    c = [[ReplayInputContext alloc] initWithClient:self];
    objc_setAssociatedObject(self, &key, c, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  return c;
}

// Per class, permanent, installed on the first lookup of the web view.
static void installReplayInputContext(NSView *web) {
  static BOOL done;
  if (done || !web) return;
  done = YES;
  Method m = class_getInstanceMethod(web.class, @selector(inputContext));
  if (!m) {
    hlog(@"input context: %@ has no inputContext method, not replaced (text input will not replay)",
         NSStringFromClass(web.class));
    return;
  }
  class_replaceMethod(web.class, @selector(inputContext), (IMP)replayInputContext, method_getTypeEncoding(m));
  hlog(@"input context replaced on %@", NSStringFromClass(web.class));
}

static NSView *findView(NSView *v, NSString *name) {
  if ([NSStringFromClass(v.class) containsString:name]) return v;
  for (NSView *s in v.subviews) {
    if (NSView *f = findView(s, name)) return f;
  }
  return nil;
}

static NSString *cgBase64(NSEvent *e) {
  if (!e.CGEvent) return nil;
  NSData *d = CFBridgingRelease(CGEventCreateData(kCFAllocatorDefault, e.CGEvent));
  return [d base64EncodedStringWithOptions:0];
}

#pragma mark - Host state

@interface Tab : NSObject {
 @public
  CefRefPtr<CefBrowser> cef;
}
@property int tid;
@property(strong) ShadowWindow *window;
@property uint32_t lastCtx;
@property double lastScale;
@property double lastBacking;
@property BOOL closing;
@property(strong) NSString *pendingURL;  // nav before the browser exists
@property(weak) NSView *mouseTarget;     // hit view of the last mouse down
@property(strong) PCEFDevTools *devtools;
@property(strong) PCEFScreencast *cast;
@property(strong) NSDictionary *pendingCast;  // cast asked before the browser exists
@end
@implementation Tab
@end

// The client socket is closed only once every dispatch source on it has been
// cancelled (closing it under a live source is undefined): each source holds
// a reference, released in its cancel handler; the last release closes.
@interface FdRef : NSObject
@property(readonly) int fd;
- (instancetype)initWithFd:(int)fd;
- (void)attach:(dispatch_source_t)src;
@end
@implementation FdRef {
  int refs_;
}
- (instancetype)initWithFd:(int)fd {
  if ((self = [super init])) _fd = fd;
  return self;
}
- (void)attach:(dispatch_source_t)src {
  refs_++;
  FdRef *me = self;
  dispatch_source_set_cancel_handler(src, ^{
    if (--me->refs_ == 0) close(me.fd);
  });
}
@end

@interface Host : NSObject
@property(strong) FdRef *clientRef;
@property(strong) NSString *socketPath;
@property(strong) NSMutableArray<Tab *> *tabs;
@property(weak) Tab *current;
@property int nextTid;
@property int listenFd;
@property int clientFd;
@property(strong) dispatch_source_t acceptSrc;
@property(strong) dispatch_source_t readSrc;
@property(strong) dispatch_source_t writeSrc;
@property(strong) NSMutableData *inbuf;
@property(strong) NSMutableData *outbuf;
@property(strong) NSTimer *poller;
@property BOOL quitting;
@property BOOL contextReady;
@property(strong) NSDictionary *pendingCreate;
@property BOOL firstCtxLogged;
@property BOOL cdpEvents;  // the client sent a cdp call: forward page events
- (void)send:(NSDictionary *)msg;
- (void)quit;
- (void)tabCreated:(Tab *)t;
- (void)tabClosed:(Tab *)t;
- (void)createURL:(NSString *)url width:(double)w height:(double)h;
- (void)startDevTools:(Tab *)t;
@end

static Host *gHost;

#pragma mark - Counter log (locked-screen runs)

// PCEF_LOG_COUNTER=1: once a second ask the page for window.__counter() (via
// a PCEF:-prefixed console message, answered on the main thread) and append
// `t=<s> frames=<n> wall=<ms> locked=<0|1> console=<0|1>` to PCEF_COUNTER_LOG.
// frames=-1: the page did not answer within the second (stalled or throttled).
// PCEF_EXIT_AFTER=<s>: quit cleanly after that many seconds.
static FILE *gCounterLog;
static BOOL gCounterPending;
static CFTimeInterval gCounterT0;
static NSTimer *gCounterTimer;
static id gActivity;

static void sessionState(int *locked, int *onConsole) {
  *locked = 0;
  *onConsole = -1;
  CFDictionaryRef d = CGSessionCopyCurrentDictionary();
  if (!d) return;
  NSDictionary *s = (__bridge_transfer NSDictionary *)d;
  *locked = [s[@"CGSSessionScreenIsLocked"] boolValue] ? 1 : 0;
  if (s[@"kCGSSessionOnConsoleKey"]) *onConsole = [s[@"kCGSSessionOnConsoleKey"] boolValue] ? 1 : 0;
}

static void counterWrite(long frames) {
  if (!gCounterLog) return;
  int locked, onConsole;
  sessionState(&locked, &onConsole);
  fprintf(gCounterLog, "t=%.1f frames=%ld wall=%.0f locked=%d console=%d\n", CACurrentMediaTime() - gCounterT0, frames,
          NSDate.date.timeIntervalSince1970 * 1000.0, locked, onConsole);
  fflush(gCounterLog);
}

// Called from OnConsoleMessage with "ctr <n>".
static void counterReply(NSString *body) {
  if (!gCounterPending) return;
  gCounterPending = NO;
  counterWrite(atol([body substringFromIndex:4].UTF8String));
}

static void counterStart(Tab *(^current)(void), void (^eval)(Tab *, const char *)) {
  const char *on = getenv("PCEF_LOG_COUNTER");
  if (!on || !*on || *on == '0' || gCounterTimer) return;
  const char *p = getenv("PCEF_COUNTER_LOG");
  NSString *path = p && *p ? @(p) : [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/percolator-spike/lock.log"];
  [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  gCounterLog = fopen(path.UTF8String, "w");  // truncate
  if (!gCounterLog) {
    hlog(@"counter log: cannot open %@", path);
    return;
  }
  // Keep App Nap off: the daemon would do the same for a browser it owns.
  gActivity = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep
                                                           reason:@"pcef counter run"];
  gCounterT0 = CACurrentMediaTime();
  hlog(@"counter log %@", path);
  gCounterTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *) {
    if (gCounterPending) counterWrite(-1);  // previous question unanswered
    Tab *t = current();
    if (!t) return;
    gCounterPending = YES;
    eval(t, "console.log('PCEF:ctr ' + (window.__counter ? window.__counter() : -1));");
  }];
}

#pragma mark - CEF client

class Client : public CefClient,
               public CefLifeSpanHandler,
               public CefDisplayHandler,
               public CefKeyboardHandler,
               public CefJSDialogHandler {
 public:
  explicit Client(Tab *t) : tab_(t) {}
  CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }

  // alert/confirm/prompt/beforeunload: never a native dialog (it would be a
  // window of this background app, on the person's screen, and the page
  // would wait on it). Answered at once, as if dismissed: alert accepted,
  // confirm false, prompt cancelled, leaving the page allowed. Logged and
  // reported to the client (the product's viewer would show its own UI).
  bool OnJSDialog(CefRefPtr<CefBrowser>, const CefString &origin_url, JSDialogType type, const CefString &message,
                  const CefString &, CefRefPtr<CefJSDialogCallback> callback, bool &suppress) override {
    suppress = false;
    const char *kind = type == JSDIALOGTYPE_ALERT ? "alert" : type == JSDIALOGTYPE_CONFIRM ? "confirm" : "prompt";
    const char *action = type == JSDIALOGTYPE_ALERT ? "accepted" : type == JSDIALOGTYPE_CONFIRM ? "rejected" : "cancelled";
    report(kind, str(message), str(origin_url), action);
    callback->Continue(type == JSDIALOGTYPE_ALERT, CefString());
    return true;
  }
  bool OnBeforeUnloadDialog(CefRefPtr<CefBrowser> browser, const CefString &message, bool is_reload,
                            CefRefPtr<CefJSDialogCallback> callback) override {
    auto frame = browser->GetMainFrame();
    report(is_reload ? "beforeunload-reload" : "beforeunload", str(message), frame ? str(frame->GetURL()) : @"", "leave");
    callback->Continue(true, CefString());
    return true;
  }
  static void report(const char *kind, NSString *message, NSString *url, const char *action) {
    NSString *msg = message.length > 256
                        ? [[message substringWithRange:[message rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 256)]]
                              stringByAppendingString:@"…"] : (message ?: @"");
    hlog(@"dialog {type=%s,message=%@,url=%@,action=%s}", kind, msg, url, action);
    [gHost send:@{@"t" : @"dialog", @"type" : @(kind), @"message" : msg, @"url" : url ?: @"", @"action" : @(action)}];
  }
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefKeyboardHandler> GetKeyboardHandler() override { return this; }

  // ⌘-keys the page didn't consume. Editing commands run here (no menu in
  // this background app can target them); the rest goes back to the viewer
  // so its own menus still work while the page is focused.
  bool OnKeyEvent(CefRefPtr<CefBrowser> browser, const CefKeyEvent &event, CefEventHandle os) override {
    if (event.type != KEYEVENT_RAWKEYDOWN || !(event.modifiers & EVENTFLAG_COMMAND_DOWN)) return false;
    // Pressing ⌘ itself (a flagsChanged event) also arrives here as a raw
    // key down with the command flag: only a real keyDown is a shortcut, and
    // only a keyDown may be bounced (the viewer reads its characters).
    NSEvent *ns = (__bridge NSEvent *)os;
    if (!ns || ns.type != NSEventTypeKeyDown) return false;
    auto frame = browser->GetFocusedFrame();
    if (!frame) frame = browser->GetMainFrame();
    auto host = browser->GetHost();
    if (!frame || !host) return false;
    bool shift = event.modifiers & EVENTFLAG_SHIFT_DOWN;
    const char *done = nullptr;
    switch (event.unmodified_character) {
      case 'c': frame->Copy(); done = "copy"; break;
      case 'v': frame->Paste(); done = "paste"; break;
      case 'x': frame->Cut(); done = "cut"; break;
      case 'a': frame->SelectAll(); done = "selectAll"; break;
      case 'z': shift ? frame->Redo() : frame->Undo(); done = shift ? "redo" : "undo"; break;
      case '=': case '+': host->SetZoomLevel(host->GetZoomLevel() + 0.5); done = "zoomIn"; break;
      case '-': host->SetZoomLevel(host->GetZoomLevel() - 0.5); done = "zoomOut"; break;
      case '0': host->SetZoomLevel(0); done = "zoomReset"; break;
    }
    if (done) {
      hlog(@"key command %s", done);
      return true;
    }
    if (NSString *d = cgBase64(ns)) {
      hlog(@"key unhandled, bounced to viewer (char %d)", event.unmodified_character);
      [gHost send:@{@"t" : @"unhandled", @"d" : d}];
    }
    return true;
  }

  // The viewer owns the real cursor.
  bool OnCursorChange(CefRefPtr<CefBrowser>, CefCursorHandle, cef_cursor_type_t type, const CefCursorInfo &) override {
    [gHost send:@{@"t" : @"cursor", @"type" : @(type)}];
    return true;
  }

  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    Tab *t = tab_;
    if (!t) return;
    t->cef = browser;
    NSView *v = (__bridge NSView *)browser->GetHost()->GetWindowHandle();
    v.frame = t.window.contentView.bounds;
    v.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [gHost tabCreated:t];
    [gHost startDevTools:t];
    if (NSString *u = t.pendingURL) {
      t.pendingURL = nil;
      browser->GetMainFrame()->LoadURL(u.UTF8String);
    }
    if (t.closing) browser->GetHost()->CloseBrowser(true);
  }
  // Never open a window from the host: it would belong to this background
  // process. Cancel and report the URL; the viewer decides.
  bool OnBeforePopup(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, int, const CefString &target_url, const CefString &,
                     WindowOpenDisposition, bool user_gesture, const CefPopupFeatures &, CefWindowInfo &,
                     CefRefPtr<CefClient> &, CefBrowserSettings &, CefRefPtr<CefDictionaryValue> &, bool *) override {
    hlog(@"popup cancelled %@ gesture=%d", str(target_url), user_gesture);
    [gHost send:@{@"t" : @"popup", @"url" : str(target_url), @"gesture" : @(user_gesture)}];
    return true;
  }
  // The default (performClose: on the browser's window) does nothing for a
  // borderless window: tear the view down here, which finishes the close.
  bool DoClose(CefRefPtr<CefBrowser> browser) override {
    NSView *v = (__bridge NSView *)browser->GetHost()->GetWindowHandle();
    dispatch_async(dispatch_get_main_queue(), ^{ [v removeFromSuperview]; });
    return true;
  }
  void OnBeforeClose(CefRefPtr<CefBrowser>) override {
    if (Tab *t = tab_) [gHost tabClosed:t];
  }

  bool OnConsoleMessage(CefRefPtr<CefBrowser>, cef_log_severity_t, const CefString &message, const CefString &,
                        int) override {
    NSString *m = str(message);
    if ([m hasPrefix:@"PCEF:ctr "]) {
      counterReply([m substringFromIndex:5]);
      return true;
    }
    if ([m hasPrefix:@"PCEF:"]) {
      NSString *body = [m substringFromIndex:5];
      hlog(@"page %@", body.length > 2000 ? [[body substringToIndex:2000] stringByAppendingString:@"…"] : body);
      [gHost send:@{@"t" : @"console", @"msg" : body}];
    }
    return false;
  }
  void OnTitleChange(CefRefPtr<CefBrowser>, const CefString &title) override {
    Tab *t = tab_;
    hlog(@"title tab=%d %@", t.tid, str(title));
    [gHost send:@{@"t" : @"title", @"v" : str(title)}];
  }

 private:
  __weak Tab *tab_;
  IMPLEMENT_REFCOUNTING(Client);
};

class App : public CefApp, public CefBrowserProcessHandler {
 public:
  CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }

  void OnBeforeCommandLineProcessing(const CefString &, CefRefPtr<CefCommandLine> cl) override {
    // The shadow window is transparent and usually covered: never let
    // Chromium treat it as hidden (also keeps pages running while locked).
    cl->AppendSwitch("disable-backgrounding-occluded-windows");
    cl->AppendSwitch("disable-renderer-backgrounding");
    cl->AppendSwitch("disable-background-timer-throttling");
    // No Keychain prompt for the cookie encryption key.
    cl->AppendSwitch("use-mock-keychain");
    // No web notifications. Not enough to stop the macOS notification
    // permission prompt: blockNotificationCenter() does that.
    cl->AppendSwitch("disable-notifications");
    // No local-network traffic (macOS asks "Allow … to find devices on local
    // networks?" for the first one, attributed to the responsible app).
    // Chromium's own DNS client (AsyncDns) sends UDP straight to the
    // system's nameserver, which on most networks is the LAN router: that
    // was the trigger (net log: UDP to <router>:53 within a second of
    // startup, resolving update.googleapis.com and www.google.com). Without
    // it, lookups go through getaddrinfo (mDNSResponder, a system daemon,
    // does the traffic). Background networking and the media router's
    // Cast/DIAL discovery (multicast) are asked off too. Still seen with
    // these switches (internet, not local network): a component update
    // check and a www.google.com request at startup.
    cl->AppendSwitch("disable-background-networking");
    cl->AppendSwitch("disable-component-update");
    std::string off = "AsyncDns,MediaRouter,DialMediaRouteProvider,CastMediaRouteProvider,OptimizationHints";
    std::string prev = cl->GetSwitchValue("disable-features").ToString();
    cl->AppendSwitchWithValue("disable-features", prev.empty() ? off : prev + "," + off);
  }

  void OnContextInitialized() override {
    hlog(@"context initialized");
    if (const char *ex = getenv("PCEF_EXIT_AFTER")) {
      double secs = atof(ex);
      if (secs > 0)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
          hlog(@"PCEF_EXIT_AFTER reached");
          [gHost quit];
        });
    }
    gHost.contextReady = YES;
    const char *url = getenv("PCEF_URL");
    if (url && *url) [gHost createURL:@(url) width:1000 height:700];
    if (NSDictionary *m = gHost.pendingCreate) {
      gHost.pendingCreate = nil;
      [gHost createURL:m[@"url"] width:[m[@"w"] doubleValue] height:[m[@"h"] doubleValue]];
    }
  }

 private:
  IMPLEMENT_REFCOUNTING(App);
};

#pragma mark - Layer finder

static CALayerHost *findLayerHost(CALayer *l) {
  static Class cls = NSClassFromString(@"CALayerHost");
  if (!cls) return nil;
  if ([l isKindOfClass:cls]) return (CALayerHost *)l;
  for (CALayer *s in l.sublayers) {
    if (CALayerHost *h = findLayerHost(s)) return h;
  }
  return nil;
}

static void dumpChain(CALayerHost *h) {
  for (CALayer *l = h; l; l = l.superlayer) {
    CATransform3D x = l.transform;
    hlog(@"LAYER %@ frame=%@ bounds=%@ anchor=%@ pos=%@ flipped=%d xform=(%g,%g,%g,%g) sub=(%g,%g) contentsScale=%g",
         NSStringFromClass(l.class), NSStringFromRect(l.frame), NSStringFromRect(l.bounds),
         NSStringFromPoint(l.anchorPoint), NSStringFromPoint(l.position), l.geometryFlipped, x.m11, x.m22, x.m41,
         x.m42, l.sublayerTransform.m11, l.sublayerTransform.m22, l.contentsScale);
  }
}

#pragma mark - Host

@implementation Host

- (void)createURL:(NSString *)url width:(double)w height:(double)h {
  if (self.quitting) return;
  if (!self.contextReady) {  // a client asked before CEF was up
    self.pendingCreate = @{@"url" : url ?: @"", @"w" : @(w), @"h" : @(h)};
    return;
  }
  if (w < 1 || h < 1) {
    w = 1000;
    h = 700;
  }
  Tab *t = [Tab new];
  t.tid = ++self.nextTid;
  NSRect r = NSMakeRect(0, 0, w, h);
  ShadowWindow *win = [[ShadowWindow alloc] initWithContentRect:r
                                                      styleMask:NSWindowStyleMaskBorderless
                                                        backing:NSBackingStoreBuffered
                                                          defer:NO];
  win.releasedWhenClosed = NO;
  win.alphaValue = 0;
  win.ignoresMouseEvents = YES;
  win.hasShadow = NO;
  win.opaque = NO;
  win.collectionBehavior = NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorIgnoresCycle |
                           NSWindowCollectionBehaviorFullScreenAuxiliary |
                           NSWindowCollectionBehaviorCanJoinAllSpaces;
  win.contentView.wantsLayer = YES;
  [win orderBack:nil];
  t.window = win;
  [self.tabs addObject:t];
  self.current = t;

  CefWindowInfo info;
  info.SetAsChild((__bridge CefWindowHandle)win.contentView, CefRect(0, 0, (int)w, (int)h));
  info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
  CefBrowserSettings bs;
  NSString *u = url.length ? url : @"about:blank";
  hlog(@"create tab=%d %.0fx%.0f %@", t.tid, w, h, u);
  CefBrowserHost::CreateBrowser(info, new Client(t), u.UTF8String, bs, nullptr, nullptr);
}

- (void)tabCreated:(Tab *)t {
  hlog(@"browser created tab=%d windowNumber=%ld backingScale=%g", t.tid, (long)t.window.windowNumber,
       t.window.backingScaleFactor);
  counterStart(^Tab *{ return self.current; },
               ^(Tab *x, const char *js) {
                 if (x->cef) x->cef->GetMainFrame()->ExecuteJavaScript(js, "", 0);
               });
  if (!self.poller) {
    // Chromium's context id changes when the GPU process recreates the
    // surface (navigation, resize to a new size class, GPU restart): poll.
    self.poller = [NSTimer scheduledTimerWithTimeInterval:1.0 / 30
                                                  repeats:YES
                                                    block:^(NSTimer *) {
                                                      for (Tab *x in self.tabs) [self pollLayer:x];
                                                    }];
  }
  [self pollLayer:t];
}

- (void)tabClosed:(Tab *)t {
  hlog(@"browser closed tab=%d", t.tid);
  [t.cast stop];
  [t.devtools close];
  t->cef = nullptr;
  [t.window orderOut:nil];
  [self.tabs removeObject:t];
  if (self.quitting && !self.tabs.count) CefQuitMessageLoop();
}

- (void)pollLayer:(Tab *)t {
  CALayerHost *h = findLayerHost(t.window.contentView.layer);
  if (!h || !h.contextId) return;
  double scale = h.transform.m11 ? 1.0 / h.transform.m11 : t.window.backingScaleFactor;
  // The window's device pixel ratio: `scale` alone can't tell 1x from 2x.
  double backing = t.window.backingScaleFactor;
  if (h.contextId == t.lastCtx && scale == t.lastScale && backing == t.lastBacking) return;
  if (getenv("PCEF_DUMP_LAYERS")) dumpChain(h);
  t.lastCtx = h.contextId;
  t.lastScale = scale;
  t.lastBacking = backing;
  if (!self.firstCtxLogged) {
    self.firstCtxLogged = YES;
    hlog(@"first ctx after %.3fs", CACurrentMediaTime() - gStart);
  }
  hlog(@"ctx %u scale %g backing %g tab=%d", h.contextId, scale, backing, t.tid);
  if (t == self.current)
    [self send:@{@"t" : @"ctx", @"id" : @(h.contextId), @"scale" : @(scale), @"backing" : @(backing)}];
}

- (void)quit {
  if (self.quitting) return;
  self.quitting = YES;
  hlog(@"quitting (%lu tabs)", (unsigned long)self.tabs.count);
  [self.poller invalidate];
  for (Tab *t in self.tabs) [t.cast stop];
  if (!self.tabs.count) {
    CefQuitMessageLoop();
    return;
  }
  for (Tab *t in [self.tabs copy]) {
    if (t->cef) t->cef->GetHost()->CloseBrowser(true);
    else t.closing = YES;
  }
  // Safety net: never hang on shutdown.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    hlog(@"shutdown timed out");
    exit(0);
  });
}

#pragma mark Socket

- (void)listen {
  [NSFileManager.defaultManager createDirectoryAtPath:self.socketPath.stringByDeletingLastPathComponent
                          withIntermediateDirectories:YES
                                           attributes:nil
                                                error:nil];
  struct sockaddr_un a = {.sun_family = AF_UNIX};
  const char *path = self.socketPath.fileSystemRepresentation;
  if (strlen(path) >= sizeof a.sun_path) {
    hlog(@"socket path too long (%zu >= %zu): %s", strlen(path), sizeof a.sun_path, path);
    exit(1);
  }
  strlcpy(a.sun_path, path, sizeof a.sun_path);
  unlink(path);
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd < 0 || bind(fd, (struct sockaddr *)&a, sizeof a) || ::listen(fd, 4)) {
    hlog(@"listen failed: %s", strerror(errno));
    exit(1);
  }
  chmod(path, 0600);
  self.listenFd = fd;
  self.clientFd = -1;
  hlog(@"listening on %s", path);
  hlog(@"js dialogs: answered by the host, never shown");
  self.acceptSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, dispatch_get_main_queue());
  dispatch_source_set_event_handler(self.acceptSrc, ^{
    int c = accept(fd, NULL, NULL);
    if (c < 0) return;
    [self dropClient];
    int on = 1;
    setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
    fcntl(c, F_SETFL, fcntl(c, F_GETFL) | O_NONBLOCK);
    fcntl(c, F_SETFD, FD_CLOEXEC);
    self.clientFd = c;
    self.clientRef = [[FdRef alloc] initWithFd:c];
    self.inbuf = [NSMutableData data];
    self.outbuf = [NSMutableData data];
    self.readSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, c, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(self.readSrc, ^{ [self readClient]; });
    [self.clientRef attach:self.readSrc];
    dispatch_resume(self.readSrc);
    hlog(@"client connected");
    // Resend the current layer to the new client.
    for (Tab *t in self.tabs) t.lastCtx = 0;
    for (Tab *t in self.tabs) [self pollLayer:t];
  });
  dispatch_resume(self.acceptSrc);
}

- (void)dropClient {
  if (self.clientFd < 0) return;
  // The fd closes in the last source's cancel handler (FdRef).
  if (self.readSrc) dispatch_source_cancel(self.readSrc);
  if (self.writeSrc) dispatch_source_cancel(self.writeSrc);
  self.readSrc = nil;
  self.writeSrc = nil;
  self.clientRef = nil;
  self.clientFd = -1;
  self.outbuf = nil;
  self.inbuf = nil;
  hlog(@"client dropped");
  self.cdpEvents = NO;
  // No viewer: stop claiming focus and casting, but keep the pages running.
  for (Tab *t in self.tabs) {
    t.pendingCast = nil;
    [t.cast stop];
    t.window.spoofKey = NO;
    if (t->cef) t->cef->GetHost()->SetFocus(false);
  }
}

- (void)readClient {
  char buf[65536];
  ssize_t n = read(self.clientFd, buf, sizeof buf);
  if (n < 0 && (errno == EAGAIN || errno == EINTR)) return;
  if (n <= 0) {
    [self dropClient];
    return;
  }
  [self.inbuf appendBytes:buf length:n];
  const char *p = (const char *)self.inbuf.bytes;
  NSUInteger len = self.inbuf.length, start = 0;
  for (NSUInteger i = 0; i < len; i++) {
    if (p[i] != '\n') continue;
    NSData *line = [NSData dataWithBytes:p + start length:i - start];
    start = i + 1;
    id m = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
    if ([m isKindOfClass:NSDictionary.class]) {
      // Belt and braces: the handlers type-check every field, but nothing a
      // client sends may take the host down.
      @try {
        [self handle:m];
      } @catch (NSException *e) {
        hlog(@"message dropped, %@: %@", e.name, e.reason);
      }
    }
    if (self.clientFd < 0) return;  // dropped while handling
  }
  [self.inbuf replaceBytesInRange:NSMakeRange(0, start) withBytes:NULL length:0];
  if (self.inbuf.length > kMaxLine) {
    hlog(@"client sent %lu bytes without a newline, dropping", (unsigned long)self.inbuf.length);
    [self dropClient];
  }
}

// Writes never block the main thread (every page runs on it): what the
// client can't take yet is queued and flushed when the socket is writable;
// a client that falls far behind is dropped.
- (void)send:(NSDictionary *)msg {
  if (self.clientFd < 0) return;
  NSData *d = [NSJSONSerialization dataWithJSONObject:msg options:0 error:nil];
  if (!d) return;
  [self.outbuf appendData:d];
  [self.outbuf appendBytes:"\n" length:1];
  if (self.outbuf.length > 16 << 20) {
    hlog(@"client too slow, dropping");
    [self dropClient];
    return;
  }
  [self flush];
}

- (void)flush {
  while (self.clientFd >= 0 && self.outbuf.length) {
    ssize_t w = write(self.clientFd, self.outbuf.bytes, self.outbuf.length);
    if (w < 0 && errno == EINTR) continue;
    if (w < 0 && errno == EAGAIN) break;
    if (w <= 0) {
      [self dropClient];
      return;
    }
    [self.outbuf replaceBytesInRange:NSMakeRange(0, w) withBytes:NULL length:0];
  }
  if (self.clientFd < 0) return;
  if (self.outbuf.length && !self.writeSrc) {
    self.writeSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_WRITE, self.clientFd, 0, dispatch_get_main_queue());
    __weak Host *weak = self;
    dispatch_source_set_event_handler(self.writeSrc, ^{ [weak flush]; });
    [self.clientRef attach:self.writeSrc];
    dispatch_resume(self.writeSrc);
  } else if (!self.outbuf.length && self.writeSrc) {
    dispatch_source_cancel(self.writeSrc);
    self.writeSrc = nil;
  }
}

- (void)handle:(NSDictionary *)m {
  NSString *t = jstr(m[@"t"]);
  Tab *cur = self.current;
  if (!t) return;
  if ([t isEqualToString:@"create"]) {
    NSString *url = jstr(m[@"url"]) ?: @"";
    [self createURL:url width:jdbl(m[@"w"]) height:jdbl(m[@"h"])];
  } else if ([t isEqualToString:@"geom"]) {
    if (!cur) return;
    double w = jdbl(m[@"w"]), h = jdbl(m[@"h"]);
    if (!(w >= 1 && h >= 1 && w <= 16384 && h <= 16384)) return;  // also rejects NaN
    NSRect f = cur.window.frame;
    // Screen origin is optional (bottom-left, points); size is in points.
    NSNumber *x = jnum(m[@"x"]), *y = jnum(m[@"y"]);
    NSPoint o = x && y ? NSMakePoint(x.doubleValue, y.doubleValue) : f.origin;
    [cur.window setFrame:NSMakeRect(o.x, o.y, w, h) display:NO];
    NSInteger below = jnum(m[@"wid"]).integerValue;
    if (below) [cur.window orderWindow:NSWindowBelow relativeTo:below];
    hlog(@"geom tab=%d %.0fx%.0f at %.0f,%.0f%@", cur.tid, w, h, o.x, o.y,
         below ? [NSString stringWithFormat:@" below %ld", (long)below] : @"");
    [self pollLayer:cur];
    [cur.cast resize:[self pixels:cur]];
  } else if ([t isEqualToString:@"nav"]) {
    NSString *url = jstr(m[@"url"]);
    if (!cur || !url) return;
    hlog(@"nav tab=%d %@%@", cur.tid, url, cur->cef ? @"" : @" (pending)");
    if (cur->cef) cur->cef->GetMainFrame()->LoadURL(url.UTF8String);
    else cur.pendingURL = url;
  } else if ([t isEqualToString:@"eval"]) {
    NSString *js = jstr(m[@"js"]);
    if (!cur || !cur->cef || !js) return;
    cur->cef->GetMainFrame()->ExecuteJavaScript(js.UTF8String, "", 0);
  } else if ([t isEqualToString:@"input"]) {
    if (cur) [self replay:m into:cur];
  } else if ([t isEqualToString:@"text"]) {
    // Text input outside a key press (IME candidate picked with the mouse,
    // Press-and-Hold accent menu, dictation).
    NSView<NSTextInputClient> *web = (NSView<NSTextInputClient> *)[self webView:cur];
    if (!web) return;
    if (cur.window.firstResponder != web) [cur.window makeFirstResponder:web];
    applyCalls(web, m[@"calls"]);
    pushTextState(web);
  } else if ([t isEqualToString:@"focus"]) {
    NSNumber *flag = jnum(m[@"on"]);
    if (!cur || !flag) return;
    BOOL on = flag.boolValue;
    cur.window.spoofKey = on;
    if (on) [cur.window makeFirstResponder:[self webView:cur]];
    [NSNotificationCenter.defaultCenter
        postNotificationName:on ? NSWindowDidBecomeKeyNotification : NSWindowDidResignKeyNotification
                      object:cur.window];
    if (cur->cef) cur->cef->GetHost()->SetFocus(on);
    hlog(@"focus tab=%d %@", cur.tid, on ? @"on" : @"off");
  } else if ([t isEqualToString:@"cdp"]) {
    [self cdpCall:m[@"m"] tab:cur];
  } else if ([t isEqualToString:@"cast"]) {
    [self castRequest:m tab:cur];
  } else if ([t isEqualToString:@"keyframe"]) {
    [cur.cast requestKeyframe];
  }
}

#pragma mark DevTools and screencast

// The tab's size in device pixels.
- (NSSize)pixels:(Tab *)t {
  NSSize pt = t.window.contentView.bounds.size;
  double s = t.window.backingScaleFactor ?: 2;
  return NSMakeSize(round(pt.width * s), round(pt.height * s));
}

- (void)startDevTools:(Tab *)t {
  if (t.devtools || !t->cef) return;
  PCEFDevTools *dt = [[PCEFDevTools alloc] initWithBrowser:t->cef];
  t.devtools = dt;
  PCEFScreencast *cast = [[PCEFScreencast alloc] initWithDevTools:dt];
  if (const char *b = getenv("PCEF_CAST_BITRATE"); b && atoi(b) > 0) cast.bitrate = atoi(b);
  t.cast = cast;
  __weak Tab *wt = t;
  __weak Host *wh = self;
  dt.onEvent = ^(NSString *method, const void *params, size_t size) {
    Tab *tab = wt;
    Host *h = wh;
    if (!tab || !h) return;
    if ([method isEqualToString:@"Page.screencastFrame"]) {
      // The host's own (remote video): handed on raw, never parsed here.
      [tab.cast frame:[NSData dataWithBytes:params length:size]];
      return;
    }
    if (!h.cdpEvents || tab != h.current || size > kMaxCDPEvent) return;
    [h send:@{@"t" : @"cdp", @"m" : @{@"method" : method, @"params" : PCEFJSON(params, size)}}];
  };
  hlog(@"devtools attached tab=%d (in-process, no debugging port)", t.tid);
  if (NSDictionary *m = t.pendingCast) {
    t.pendingCast = nil;
    [self castRequest:m tab:t];
  }
}

// What a client may call over cdp (an allowlist; everything else gets
// {"code":-32601,"message":"method not allowed"}). Only the page's own
// target: no sessionId (attaching to other targets, workers or the browser),
// no Target.*/Browser.*/Storage.*/IO.*/Fetch.*/Network.* (cookies, files,
// other pages, request interception). Allowed:
//   Runtime.evaluate, Runtime.callFunctionOn   (page JS, as the page)
//   Page.captureScreenshot, Page.getLayoutMetrics, Page.getNavigationHistory
//   Page.navigate                              http, https, file URLs only
//   DOM.* except DOM.setFileInputFiles         (would hand local files to the page)
//   Input.*, Accessibility.*, Log.*, Console.*
//   Emulation.setEmulatedMedia, Emulation.setDeviceMetricsOverride
// The screencast methods are the host's own (a client starting, stopping
// or acking it would break the remote video's pacing): "reserved by the host".
static NSDictionary *cdpRefusal(NSString *method, NSDictionary *params, BOOL hasSession) {
  if ([method hasPrefix:@"Page.screencast"] || [method isEqualToString:@"Page.startScreencast"] ||
      [method isEqualToString:@"Page.stopScreencast"]) {
    return @{@"code" : @(-32601), @"message" : @"reserved by the host"};
  }
  if (hasSession) return @{@"code" : @(-32601), @"message" : @"sessionId not allowed"};
  static NSSet *exact = [NSSet setWithArray:@[
    @"Runtime.evaluate", @"Runtime.callFunctionOn", @"Page.captureScreenshot", @"Page.getLayoutMetrics",
    @"Page.getNavigationHistory", @"Page.navigate", @"Emulation.setEmulatedMedia", @"Emulation.setDeviceMetricsOverride"
  ]];
  static NSArray *prefixes = @[ @"DOM.", @"Input.", @"Accessibility.", @"Log.", @"Console." ];
  BOOL ok = [exact containsObject:method];
  for (NSString *p in prefixes) ok = ok || [method hasPrefix:p];
  if (!ok || [method isEqualToString:@"DOM.setFileInputFiles"]) {
    return @{@"code" : @(-32601), @"message" : @"method not allowed"};
  }
  if ([method isEqualToString:@"Page.navigate"]) {
    NSString *url = jstr(params[@"url"]);
    NSString *scheme = url ? [NSURL URLWithString:url].scheme.lowercaseString : nil;
    if (!scheme || !([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"] || [scheme isEqualToString:@"file"])) {
      return @{@"code" : @(-32602), @"message" : @"url scheme not allowed (http, https, file)"};
    }
  }
  return nil;
}

// A client's DevTools call: sent under a host-wide id, answered under the
// client's own.
- (void)cdpCall:(id)raw tab:(Tab *)t {
  NSDictionary *m = [raw isKindOfClass:NSDictionary.class] ? raw : nil;
  NSNumber *cid = jnum(m[@"id"]);
  NSString *method = jstr(m[@"method"]);
  id params = m[@"params"];
  NSString *session = m[@"sessionId"] ? jstr(m[@"sessionId"]) : nil;
  if (!m || !cid || !method.length || method.length > kMaxCDPMethod || (params && ![params isKindOfClass:NSDictionary.class]) ||
      (m[@"sessionId"] && (!session || session.length > kMaxCDPMethod))) {
    hlog(@"cdp: malformed call dropped");
    if (cid) [self send:@{@"t" : @"cdp", @"m" : @{@"id" : cid, @"error" : @{@"message" : @"malformed call"}}}];
    return;
  }
  if (NSDictionary *err = cdpRefusal(method, params, m[@"sessionId"] != nil)) {
    hlog(@"cdp: %@ refused (%@)", method, err[@"message"]);
    [self send:@{@"t" : @"cdp", @"m" : @{@"id" : cid, @"error" : err}}];
    return;
  }
  if (!t.devtools) {
    [self send:@{@"t" : @"cdp", @"m" : @{@"id" : cid, @"error" : @{@"message" : @"no page"}}}];
    return;
  }
  if (t.devtools.pendingCount >= kPCEFMaxPendingCalls) {
    [self send:@{@"t" : @"cdp", @"m" : @{@"id" : cid, @"error" : @{@"code" : @(-32000), @"message" : @"too many calls in flight"}}}];
    return;
  }
  self.cdpEvents = YES;
  __weak Host *wh = self;
  int mid = [t.devtools send:method
                      params:params
                   sessionId:session
                        then:^(BOOL ok, NSData *json) {
                          [wh send:@{@"t" : @"cdp", @"m" : @{@"id" : cid, ok ? @"result" : @"error" : PCEFJSON(json.bytes, json.length)}}];
                        }];
  if (!mid) [self send:@{@"t" : @"cdp", @"m" : @{@"id" : cid, @"error" : @{@"message" : @"not sent"}}}];
}

- (void)castRequest:(NSDictionary *)m tab:(Tab *)t {
  NSNumber *on = jnum(m[@"on"]);
  if (!t || !on) return;
  if (!on.boolValue) {
    t.pendingCast = nil;
    [t.cast stop];
    return;
  }
  double mw = jdbl(m[@"maxw"], 4096), mh = jdbl(m[@"maxh"], 4096);
  if (!(mw >= 1 && mh >= 1 && mw <= 4096 && mh <= 4096)) {  // also rejects NaN
    hlog(@"cast: size %gx%g out of range (1…4096), dropped", mw, mh);
    return;
  }
  // 4096 a side is allowed in, but the H.264 encoder takes at most a 4K
  // frame's area (4096x2304): a larger budget is scaled into it here (aspect
  // kept, even), so the screencast never sends more pixels than get encoded.
  if (mw * mh > 4096.0 * 2304.0) {
    double k = sqrt(4096.0 * 2304.0 / (mw * mh));
    double w = std::max(2.0, (double)((int)(mw * k) & ~1)), h = std::max(2.0, (double)((int)(mh * k) & ~1));
    hlog(@"cast: limit %gx%g over the encoder's 4096x2304 area, using %gx%g", mw, mh, w, h);
    mw = w;
    mh = h;
  }
  if (!t.cast) {  // before the browser exists
    t.pendingCast = m;
    return;
  }
  // Label: names the output files, so only [A-Za-z0-9._-x], ≤ 64.
  NSString *label = jstr(m[@"label"]) ?: @"cast";
  NSCharacterSet *bad = [[NSCharacterSet characterSetWithCharactersInString:
                                             @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"] invertedSet];
  if (!label.length || label.length > 64 || [label rangeOfCharacterFromSet:bad].location != NSNotFound ||
      [label hasPrefix:@"."]) {
    hlog(@"cast: bad label, dropped");
    return;
  }
  if (!t.cast.casting) {
    t.cast.label = label;
    const char *dir = getenv("PCEF_CAST_DIR");
    if (dir && *dir) {
      NSString *base = [@(dir) stringByAppendingPathComponent:[@"cast-" stringByAppendingString:label]];
      t.cast.outPath = [base stringByAppendingPathExtension:@"h264"];
      t.cast.summaryPath = [base stringByAppendingPathExtension:@"json"];
    }
  }
  [t.cast startWithPixels:[self pixels:t] maxW:(int)mw maxH:(int)mh];
}

// Chromium's RenderWidgetHostViewCocoa: the view that takes input.
- (NSView *)webView:(Tab *)t {
  if (!t) return nil;
  NSView *v = findView(t.window.contentView, @"RenderWidgetHostViewCocoa");
  installReplayInputContext(v);
  return v;
}

// Rebuilds an NSEvent from the viewer's CGEvent bytes and delivers it to
// Chromium's view the way NSWindow would, without going through NSWindow
// (which would try to activate this app on a click).
- (void)replay:(NSDictionary *)m into:(Tab *)t {
  NSView *web = [self webView:t];
  if (!web) return;
  NSString *b64 = jstr(m[@"d"]);
  if (b64.length > kMaxEventB64) {
    hlog(@"input: event payload %lu bytes, over the limit, dropped", (unsigned long)b64.length);
    return;
  }
  NSData *d = b64 ? [[NSData alloc] initWithBase64EncodedString:b64 options:0] : nil;
  CGEventRef cg = d ? CGEventCreateFromData(kCFAllocatorDefault, (__bridge CFDataRef)d) : NULL;
  if (!cg) return;
  NSEvent *src = [NSEvent eventWithCGEvent:cg];
  CFRelease(cg);
  if (!src) return;

  // Pane-local points with a top-left origin; the web view fills the shadow
  // window's content view.
  ShadowWindow *win = t.window;
  NSRect bounds = win.contentView.bounds;
  NSPoint loc = NSMakePoint(jdbl(m[@"x"]), bounds.size.height - jdbl(m[@"y"]));
  NSTimeInterval ts = NSProcessInfo.processInfo.systemUptime;
  NSInteger wn = win.windowNumber;

  switch (src.type) {
    case NSEventTypeKeyDown:
    case NSEventTypeKeyUp:
    case NSEventTypeFlagsChanged: {
      NSEvent *e;
      if (src.type == NSEventTypeFlagsChanged) {
        e = [NSEvent keyEventWithType:src.type location:NSZeroPoint modifierFlags:src.modifierFlags timestamp:ts
                         windowNumber:wn context:nil characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO
                              keyCode:src.keyCode];
        [web flagsChanged:e];
        break;
      }
      // keyDown/keyUp only from here: characters and ARepeat raise on any
      // other type.
      e = [NSEvent keyEventWithType:src.type location:NSZeroPoint modifierFlags:src.modifierFlags timestamp:ts
                       windowNumber:wn context:nil characters:src.characters ?: @""
        charactersIgnoringModifiers:src.charactersIgnoringModifiers ?: @"" isARepeat:src.ARepeat
                            keyCode:src.keyCode];
      if (!e) break;
      if (win.firstResponder != web) [win makeFirstResponder:web];
      if (src.type == NSEventTypeKeyUp) {
        [web keyUp:e];
      } else if (src.modifierFlags & NSEventModifierFlagCommand) {
        if (![web performKeyEquivalent:e]) [web keyDown:e];
      } else {
        NSArray *calls = jarr(m[@"calls"]);
        gPendingCalls = calls.count <= kMaxCalls ? calls : nil;
        [web keyDown:e];
        gPendingCalls = nil;
        pushTextState((NSView<NSTextInputClient> *)web);
      }
      break;
    }
    case NSEventTypeLeftMouseDown:
    case NSEventTypeLeftMouseUp:
    case NSEventTypeLeftMouseDragged:
    case NSEventTypeRightMouseDown:
    case NSEventTypeRightMouseUp:
    case NSEventTypeRightMouseDragged:
    case NSEventTypeOtherMouseDown:
    case NSEventTypeOtherMouseUp:
    case NSEventTypeOtherMouseDragged:
    case NSEventTypeMouseMoved:
    case NSEventTypeMouseEntered:
    case NSEventTypeMouseExited: {
      NSEventType type = src.type;
      // eventNumber, clickCount and pressure throw on tracking events
      // (entered/exited): only button events carry them.
      BOOL tracking = type == NSEventTypeMouseEntered || type == NSEventTypeMouseExited;
      BOOL button = !tracking && type != NSEventTypeMouseMoved;
      if (tracking) type = NSEventTypeMouseMoved;
      NSEvent *e = [NSEvent mouseEventWithType:type location:loc modifierFlags:src.modifierFlags timestamp:ts
                                  windowNumber:wn context:nil eventNumber:button ? src.eventNumber : 0
                                    clickCount:button ? src.clickCount : 0 pressure:button ? src.pressure : 0];
      NSView *target = web;
      BOOL down = type == NSEventTypeLeftMouseDown || type == NSEventTypeRightMouseDown ||
                  type == NSEventTypeOtherMouseDown;
      if (down) {
        NSView *hit = [win.contentView hitTest:loc];
        t.mouseTarget = hit ?: web;
        if (win.firstResponder != web) [win makeFirstResponder:web];
      }
      if (type != NSEventTypeMouseMoved && t.mouseTarget) target = t.mouseTarget;
      switch (type) {
        case NSEventTypeLeftMouseDown: [target mouseDown:e]; break;
        case NSEventTypeLeftMouseUp: [target mouseUp:e]; break;
        case NSEventTypeLeftMouseDragged: [target mouseDragged:e]; break;
        case NSEventTypeRightMouseDown: [target rightMouseDown:e]; break;
        case NSEventTypeRightMouseUp: [target rightMouseUp:e]; break;
        case NSEventTypeRightMouseDragged: [target rightMouseDragged:e]; break;
        case NSEventTypeOtherMouseDown: [target otherMouseDown:e]; break;
        case NSEventTypeOtherMouseUp: [target otherMouseUp:e]; break;
        case NSEventTypeOtherMouseDragged: [target otherMouseDragged:e]; break;
        default: [web mouseMoved:e]; break;
      }
      break;
    }
    case NSEventTypeScrollWheel:
    case NSEventTypeMagnify:
    case NSEventTypeSmartMagnify:
    case NSEventTypeRotate: {
      EventProxy *p = [EventProxy alloc];
      p.target = src;
      p.win = win;
      p.loc = loc;
      NSEvent *e = (NSEvent *)p;
      if (src.type == NSEventTypeScrollWheel) [web scrollWheel:e];
      else if (src.type == NSEventTypeMagnify) [web magnifyWithEvent:e];
      else if (src.type == NSEventTypeSmartMagnify) [web smartMagnifyWithEvent:e];
      else [web rotateWithEvent:e];
      break;
    }
    default:
      hlog(@"input type %lu not replayed", (unsigned long)src.type);
      break;
  }
  NSNumber *sent = jnum(m[@"sent"]);
  if (sent && src.type != NSEventTypeMouseMoved) {
    // Viewer send -> replayed here (same wall clock).
    double ms = NSDate.date.timeIntervalSince1970 * 1000.0 - sent.doubleValue;
    if (src.type == NSEventTypeKeyDown && [web respondsToSelector:@selector(markedRange)] &&
        [web respondsToSelector:@selector(selectedRange)]) {
      NSView<NSTextInputClient> *ti = (NSView<NSTextInputClient> *)web;
      NSRange mk = ti.markedRange, sel = ti.selectedRange;
      hlog(@"hop type=%lu ms=%.3f calls=%lu appActive=%d realKey=%d marked=%ld,%lu sel=%ld,%lu", (unsigned long)src.type,
           ms, (unsigned long)jarr(m[@"calls"]).count, NSApp.isActive, NSApp.keyWindow == win,
           mk.location == NSNotFound ? -1L : (long)mk.location, (unsigned long)mk.length,
           sel.location == NSNotFound ? -1L : (long)sel.location, (unsigned long)sel.length);
    } else {
      hlog(@"hop type=%lu ms=%.3f", (unsigned long)src.type, ms);
    }
  }
}

@end

// Tells the viewer where the selection, composition and caret are, so its
// text input system can answer IME queries (candidate window position,
// marked range) without a round trip. The caret rect is in screen points and
// lines up because the shadow window sits exactly behind the pane.
static void pushTextState(NSView<NSTextInputClient> *web) {
  if (!web || ![web respondsToSelector:@selector(selectedRange)] || ![web respondsToSelector:@selector(markedRange)] ||
      ![web respondsToSelector:@selector(firstRectForCharacterRange:actualRange:)])
    return;
  NSRange sel = web.selectedRange, marked = web.markedRange;
  NSRect r = [web firstRectForCharacterRange:sel actualRange:NULL];
  auto rng = ^(NSRange x) { return @[ @(x.location == NSNotFound ? -1 : (long long)x.location), @(x.length) ]; };
  [gHost send:@{@"t" : @"text", @"sel" : rng(sel), @"marked" : rng(marked),
                @"rect" : @[ @(r.origin.x), @(r.origin.y), @(r.size.width), @(r.size.height) ]}];
}

#pragma mark - NSApplication

// CEF on macOS needs an NSApplication that implements CefAppProtocol.
@interface HostApplication : NSApplication <CefAppProtocol> {
  BOOL handlingSendEvent_;
}
@end
@implementation HostApplication
- (BOOL)isHandlingSendEvent { return handlingSendEvent_; }
- (void)setHandlingSendEvent:(BOOL)v { handlingSendEvent_ = v; }
- (void)sendEvent:(NSEvent *)event {
  CefScopedSendingEvent scoper;
  [super sendEvent:event];
}
@end

static dispatch_source_t gSigSrc[2];

int main(int argc, char *argv[]) {
  gStart = CACurrentMediaTime();
  // Launched through LaunchServices (the viewer), stdout/stderr go nowhere
  // useful: PCEF_LOG names the log file (truncated); helper processes
  // inherit the descriptors, so their Chromium log lines land there too.
  if (const char *log = getenv("PCEF_LOG"); log && *log) {
    if (freopen(log, "w", stdout)) dup2(fileno(stdout), STDERR_FILENO);
  }
  CefScopedLibraryLoader loader;
  if (!loader.LoadInMain()) return 1;
  CefMainArgs args(argc, argv);
  @autoreleasepool {
    blockNotificationCenter();  // before NSApp and CefInitialize, see above
    [HostApplication sharedApplication];
    // Never activated, never frontmost, never key: a prohibited (background
    // only, like LSBackgroundOnly in Info.plist) app can't be activated by
    // anyone, so launching it from a frontmost app can't take focus. Input
    // never needs activation here (it's replayed into Chromium's view, and the
    // shadow window's key state is spoofed).
    NSApp.activationPolicy = NSApplicationActivationPolicyProhibited;
    hlog(@"start pid=%d", getpid());

    NSString *caches = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/percolator-spike"];
    gHost = [Host new];
    gHost.tabs = [NSMutableArray array];
    const char *sock = getenv("PCEF_SOCKET");
    gHost.socketPath = sock && *sock ? @(sock) : [caches stringByAppendingPathComponent:@"run/pcef.sock"];
    NSString *profile = [caches stringByAppendingPathComponent:@"profile"];

    CefSettings settings;
    settings.no_sandbox = true;  // sub-processes unsandboxed for now (helper.cc)
    // Name our own bundle and framework: nested in another .app, Chromium
    // would otherwise take the outer app for its bundle and fail to start.
    NSString *bundle = NSBundle.mainBundle.bundlePath;
    CefString(&settings.main_bundle_path) = bundle.UTF8String;
    CefString(&settings.framework_dir_path) =
        [bundle stringByAppendingPathComponent:@"Contents/Frameworks/Chromium Embedded Framework.framework"].UTF8String;
    settings.log_severity = LOGSEVERITY_WARNING;
    // Persistent profile (cookies incl. session cookies, local storage).
    CefString(&settings.root_cache_path) = profile.UTF8String;
    CefString(&settings.cache_path) = [profile stringByAppendingPathComponent:@"Default"].UTF8String;
    settings.persist_session_cookies = true;
    if (!CefInitialize(args, settings, new App, nullptr)) return CefGetExitCode();
    hlog(@"cef initialized");
    // One small H.264 frame before any real encode (see encoder.h).
    hlog(@"encoder warm-up %.1f ms", PCEFEncoderWarmUp() * 1000);
    [gHost listen];

    // SIGTERM/SIGINT: close browsers cleanly, then leave the message loop.
    int sigs[2] = {SIGTERM, SIGINT};
    for (int i = 0; i < 2; i++) {
      signal(sigs[i], SIG_IGN);
      gSigSrc[i] = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, sigs[i], 0, dispatch_get_main_queue());
      dispatch_source_set_event_handler(gSigSrc[i], ^{ [gHost quit]; });
      dispatch_resume(gSigSrc[i]);
    }

    // Should never fire (prohibited policy, windows that can't become key).
    // Logged so a regression shows up in host.log: a real activation would
    // make the shadow window really key, and the real resign that follows
    // would reach Chromium after the spoofed focus and drop IME compositions.
    for (NSNotificationName n in @[ NSApplicationDidBecomeActiveNotification, NSApplicationDidResignActiveNotification ]) {
      [NSNotificationCenter.defaultCenter addObserverForName:n
                                                      object:nil
                                                       queue:NSOperationQueue.mainQueue
                                                  usingBlock:^(NSNotification *note) {
                                                    hlog(@"UNEXPECTED app %@ (keyWindow %@)", note.name,
                                                         NSApp.keyWindow ? @"shadow" : @"none");
                                                  }];
    }
    hlog(@"activation policy %ld (2 = prohibited)", (long)NSApp.activationPolicy);

    CefRunMessageLoop();
    unlink(gHost.socketPath.fileSystemRepresentation);
    CefShutdown();
    hlog(@"exit");
  }
  return 0;
}
