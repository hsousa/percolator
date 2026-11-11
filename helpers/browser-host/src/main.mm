// Percolator Browser Host (#322): CEF (windowed Alloy runtime) in a background-only app owned by the daemon.
//   Percolator Browser Host --socket <path> --profile <dir> --token-fd <n>
// Startup (#341): args (exit 64) -> token from fd <n>, then closed (exit 64) -> `<path>.lock` flock (exit 75: another
// host) -> profile -> bind <path> (parent dir must be ours, 0700; socket 0600) -> CefInitialize. The owner (the daemon)
// is the first connection that authenticates (socket_server.h: uid, code signature, token); speaks NDJSON
// (protocol.h), emits `ready{version,build}` once the CEF context is initialised and the owner authenticated.
// Quits on SIGTERM/SIGINT, when the owner disconnects, after 3 failed authentications, or when no owner authenticates
// within kOwnerWait: closes every browser, flushes cookies, leaves the message loop, unlinks the socket (only if still
// ours). The lock file stays. Prints nothing on stdout.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>

#include <errno.h>
#include <signal.h>
#include <spawn.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include <time.h>

#include <atomic>
#include <climits>
#include <cstring>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <vector>

#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_cookie.h"
#include "include/cef_version.h"
#include "include/wrapper/cef_library_loader.h"
#include "args.h"
#import "encoder.h"
#include "event_limiter.h"
#include "host_app.h"
#include "launch_switches.h"
#include "log.h"
#include "media_channel.h"
#include "peer_verify.h"
#include "protocol.h"
#include "shutdown_children.h"
#include "socket_server.h"
#include "stall_watch.h"
#include "tab_manager.h"

namespace {

using pbh::Log;

constexpr int64_t kOwnerWait = 30;     // s without an owner connection -> quit
constexpr int64_t kShutdownLimit = 5;  // s from quit to forced exit
constexpr int64_t kFlushLimit = 2;     // s to wait for the cookie flush

#pragma mark - Main-thread stall watchdog

// stall_watch.h: the main queue beats every 0.25 s, a global-queue timer checks; > 1 s without a beat = a stall line in
// the host log (again every 5 s while it lasts, then its length). PBH_STALL_SAMPLE=<dir> (debugging, drive_host.py)
// also runs `sample <pid> 3` into that dir at each stall start, so the stuck main thread's stack is kept.
double UptimeSeconds() { return static_cast<double>(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9; }

pbh::StallWatch gStallWatch(1.0, 5.0);
dispatch_source_t gBeatTimer, gStallTimer;

void SampleMainThread() {
  const char* dir = getenv("PBH_STALL_SAMPLE");
  if (!dir || !*dir) return;
  static int n = 0;
  std::string pid = std::to_string(getpid());
  std::string file = std::string(dir) + "/stall-" + pid + "-" + std::to_string(++n) + ".txt";
  const char* argv[] = {"/usr/bin/sample", pid.c_str(), "3", "-file", file.c_str(), nullptr};
  pid_t child = 0;
  // Reaped on a global queue: the checker queue must keep checking meanwhile.
  if (posix_spawn(&child, argv[0], nullptr, nullptr, const_cast<char* const*>(argv), nullptr) == 0) {
    Log("main thread stall: sampling into %s", file.c_str());
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
      int st = 0;
      waitpid(child, &st, 0);
    });
  }
}

void StartStallWatch() {
  gStallWatch.Beat(UptimeSeconds());
  gBeatTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
  dispatch_source_set_timer(gBeatTimer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 4, NSEC_PER_SEC / 50);
  dispatch_source_set_event_handler(gBeatTimer, ^{
    gStallWatch.Beat(UptimeSeconds());
  });
  dispatch_resume(gBeatTimer);
  gStallTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                       dispatch_queue_create("dev.percolator.browser-host.stall", DISPATCH_QUEUE_SERIAL));
  dispatch_source_set_timer(gStallTimer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 4, NSEC_PER_SEC / 50);
  dispatch_source_set_event_handler(gStallTimer, ^{
    pbh::StallWatch::Report r = gStallWatch.Check(UptimeSeconds());
    switch (r.kind) {
      case pbh::StallWatch::Report::Kind::Stalled:
        Log("main thread stall: no beat for %.2f s", r.seconds);
        SampleMainThread();
        break;
      case pbh::StallWatch::Report::Kind::Still:
        Log("main thread stall: still no beat after %.2f s", r.seconds);
        break;
      case pbh::StallWatch::Report::Kind::Recovered:
        Log("main thread stall ended after %.2f s", r.seconds);
        break;
      case pbh::StallWatch::Report::Kind::None:
        break;
    }
  });
  dispatch_resume(gStallTimer);
}

#pragma mark - No notification centre

// Chromium builds its in-process banner notification service at startup on a pool thread, whatever
// --disable-notifications says. That calls +[NSUserNotificationCenter defaultUserNotificationCenter], which registers
// the app with usernoted, and macOS then asks the person to allow notifications for it. AppKit calls the same method
// when launching finishes. The host never posts notifications: answer nil, before NSApp and CEF start (spike #315).
void BlockNotificationCenter() {
  Class cls = NSClassFromString(@"NSUserNotificationCenter");
  Method m = cls ? class_getClassMethod(cls, @selector(defaultUserNotificationCenter)) : nullptr;
  if (!m) {
    Log("notification centre: method not found, not blocked");
    return;
  }
  method_setImplementation(m, imp_implementationWithBlock(^id(id) {
                             return nil;
                           }));
}

#pragma mark - Build id

// Same value as the daemon's BrowserHostLocation.build(of:): CFBundleVersion + "-" + executable mtime (seconds).
std::string BuildId() {
  NSBundle* bundle = NSBundle.mainBundle;
  NSString* version = [bundle objectForInfoDictionaryKey:@"CFBundleVersion"];
  if (![version isKindOfClass:NSString.class] || !version.length) version = @"unknown";
  struct stat st{};
  long long mtime = 0;
  if (bundle.executablePath && stat(bundle.executablePath.fileSystemRepresentation, &st) == 0) {
    mtime = st.st_mtimespec.tv_sec;
  }
  return std::string(version.UTF8String) + "-" + std::to_string(mtime);
}

#pragma mark - Host

class FlushDone : public CefCompletionCallback {
 public:
  explicit FlushDone(std::function<void()> fn) : fn_(std::move(fn)) {}
  void OnComplete() override { fn_(); }

 private:
  std::function<void()> fn_;
  IMPLEMENT_REFCOUNTING(FlushDone);
};

double Now() { return static_cast<double>(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9; }

// Media records out (#317): the tab manager's MediaSink over the socket's media connection. Any thread.
class SocketMediaSink final : public pbh::MediaSink {
 public:
  explicit SocketMediaSink(pbh::SocketServer* server) : server_(server) {}
  Result Send(const std::string& sid, std::string record, bool keyframe) override {
    switch (server_->SendMedia(sid, std::move(record), keyframe)) {
      case pbh::SocketServer::MediaSend::Queued: return Result::Queued;
      case pbh::SocketServer::MediaSend::Dropped: return Result::Dropped;
      case pbh::SocketServer::MediaSend::Lost: return Result::Lost;
      case pbh::SocketServer::MediaSend::NoChannel: return Result::NoChannel;
    }
    return Result::NoChannel;
  }
  void Forget(const std::string& sid) override { server_->ForgetMediaSid(sid); }

 private:
  pbh::SocketServer* server_;
};

// Main (CEF UI) thread only, except Emit/Reply (thread-safe: the limiter is locked, the server queues).
class Host final : public pbh::EventSink {
 public:
  Host(std::string token, pbh::PeerVerifier* verifier, double native_timeout)
      : server_(std::move(token), verifier),
        media_sink_(&server_),
        version_(CEF_VERSION),
        build_(BuildId()),
        tabs_(pbh::MakeTabManager(this, native_timeout, &media_sink_)) {}

  pbh::SocketServer& server() { return server_; }

  // Every event passes the per-tab rate limit (event_limiter.h); held/owed ones go out from a main-queue timer.
  bool Emit(const std::string& event, const std::string& tab, const pbh::StringMap& data) override {
    bool send;
    {
      std::lock_guard<std::mutex> lock(limiter_mutex_);
      send = limiter_.Offer(event, tab, data, Now());
    }
    if (send) {
      server_.SendEvent(pbh::FormatEvent(event, tab, data));
      return true;
    }
    ScheduleHeld();
    return pbh::EventLimiter::RefusedButHeld(event);
  }

  void Reply(int64_t id, const pbh::OpReply& r) {
    server_.SendReply(pbh::FormatReply(id, r.ok, r.code, r.message, r.result));
  }

  void OnContextInitialized() {
    Log("cef context initialised");
    context_ready_ = true;
    std::vector<pbh::Request> queued;
    queued.swap(queued_);
    for (const pbh::Request& r : queued) OnRequest(r);
    MaybeSendReady();
  }

  void OnOwnerConnected() {
    owner_ = true;
    MaybeSendReady();
  }

  void OnRequest(const pbh::Request& req) {
    if (quitting_) {
      Reply(req.id, pbh::OpReply::Error(pbh::kCodeShuttingDown, "host is quitting"));
      return;
    }
    if (req.op == "hello") {
      Reply(req.id, pbh::OpReply::Ok({{"version", version_}, {"build", build_}}));
      return;
    }
    if (req.op == "stats") {  // debugging/tests: live objects and shed events
      Reply(req.id, pbh::OpReply::Ok(Stats()));
      return;
    }
    if (!pbh::IsTabOp(req.op)) {
      Reply(req.id, pbh::OpReply::Error(pbh::kCodeUnknownOp, "unknown op " + req.op));
      return;
    }
    if (!context_ready_) {  // the daemon waits for ready; keep order anyway
      if (queued_.size() >= pbh::kMaxQueuedOps) {
        Reply(req.id, pbh::OpReply::Error(pbh::kCodeBusy, "too many requests before the browser is ready"));
        return;
      }
      queued_.push_back(req);
      return;
    }
    int64_t id = req.id;
    tabs_->Handle(req, [this, id](const pbh::OpReply& r) { Reply(id, r); });
    if (req.op == "tab.destroy") {
      std::lock_guard<std::mutex> lock(limiter_mutex_);
      limiter_.ForgetTab(req.tab);
    }
  }

  // Media connection (#317), main queue. A refused line is logged and dropped (the media direction carries no
  // replies).
  void OnMediaControl(const pbh::Request& req) {
    std::optional<pbh::MediaControl> c = pbh::ParseMediaControl(req);
    if (!c) {
      Log("media: refused %s", req.op.c_str());
      return;
    }
    tabs_->HandleMedia(*c);
  }

  void OnMediaLost(const char* why) {
    Log("media: connection lost (%s)", why);
    tabs_->MediaLost();
  }

  void Quit(const char* why) {
    if (quitting_) return;
    quitting_ = true;
    Log("quitting: %s (%d live browsers)", why, pbh::BrowserRegistry::Live());
    // Off the main queue: the main thread is inside CefShutdown (or stuck in a CEF call) when this matters.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kShutdownLimit * static_cast<int64_t>(NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                     Log("shutdown timed out, exiting");
                     server_.Close();  // Host is never freed
                     _exit(0);
                   });
    pbh::BrowserRegistry::SetOnEmpty([this] { FlushAndLeave(); });
    if (context_ready_) tabs_->CloseAll();
    if (pbh::BrowserRegistry::Live() == 0) FlushAndLeave();
  }

  void ArmOwnerWait() {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kOwnerWait * static_cast<int64_t>(NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                     if (!owner_) Quit("no owner connected");
                   });
  }

 private:
  pbh::StringMap Stats() {
    pbh::StringMap m = tabs_->Stats();
    pbh::SocketServer::Stats s = server_.GetStats();
    m["browsers"] = std::to_string(pbh::BrowserRegistry::Live());
    m["activity_held"] = pbh::BrowserRegistry::ActivityHeld() ? "1" : "0";
    m["events_shed"] = std::to_string(s.events_shed);
    m["accept_errors"] = std::to_string(s.accept_errors);
    m["auth_failures"] = std::to_string(s.auth_failures);
    m["media"] = s.media ? "1" : "0";
    std::lock_guard<std::mutex> lock(limiter_mutex_);
    m["events_rate_dropped"] = std::to_string(limiter_.dropped_total());
    return m;
  }

  // Held (coalesced) events and rate-drop reports: one main-queue timer at a time, re-armed while any remain.
  void ScheduleHeld() {
    double wait;
    {
      std::lock_guard<std::mutex> lock(limiter_mutex_);
      if (held_armed_) return;
      wait = limiter_.NextDue(Now());
      if (wait < 0) return;
      held_armed_ = true;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>((wait + 0.001) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                     std::vector<pbh::EventLimiter::Out> due;
                     {
                       std::lock_guard<std::mutex> lock(limiter_mutex_);
                       held_armed_ = false;
                       due = limiter_.TakeDue(Now());
                     }
                     for (const pbh::EventLimiter::Out& o : due) {
                       server_.SendEvent(pbh::FormatEvent(o.event, o.tab, o.data));
                     }
                     ScheduleHeld();
                   });
  }

  void MaybeSendReady() {
    if (ready_sent_ || !context_ready_ || !owner_) return;
    ready_sent_ = true;
    Emit("ready", "", {{"version", version_}, {"build", build_}});
    Log("ready (version %s, build %s)", version_.c_str(), build_.c_str());
  }

  void FlushAndLeave() {
    if (flushing_) return;
    flushing_ = true;
    CefRefPtr<CefCookieManager> cookies = context_ready_ ? CefCookieManager::GetGlobalManager(nullptr) : nullptr;
    if (!cookies || !cookies->FlushStore(new FlushDone([this] { LeaveLoop("cookies flushed"); }))) {
      LeaveLoop("no cookie store");
      return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kFlushLimit * static_cast<int64_t>(NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                     LeaveLoop("cookie flush timed out");
                   });
  }

  void LeaveLoop(const char* why) {
    if (left_) return;
    left_ = true;
    Log("leaving the message loop (%s)", why);
    CefQuitMessageLoop();
    // #453 (shutdown_children.h): off the main queue, which is inside CefShutdown by then. A healthy shutdown has
    // exited long before (the process is gone, so nothing fires).
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(pbh::kNetworkServiceGraceSeconds * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                     for (pid_t pid : pbh::NetworkServiceChildren()) {
                       Log("shutdown: network service %d still running %.1f s after the loop, killing it (#453)", pid,
                           pbh::kNetworkServiceGraceSeconds);
                       kill(pid, SIGKILL);
                     }
                   });
  }

  pbh::SocketServer server_;
  SocketMediaSink media_sink_;  // after server_ (constructed from it)
  std::string version_, build_;
  std::unique_ptr<pbh::TabManager> tabs_;
  std::vector<pbh::Request> queued_;
  std::mutex limiter_mutex_;
  pbh::EventLimiter limiter_;  // limiter_mutex_
  bool held_armed_ = false;    // limiter_mutex_
  bool context_ready_ = false, owner_ = false, ready_sent_ = false;
  bool quitting_ = false, flushing_ = false, left_ = false;
};

Host* gHost;  // process lifetime, never freed (late CEF callbacks may still reach it)
std::atomic<bool> gWarmed{false};
dispatch_source_t gSignalSources[2];

// CEF compares cache_path with root_cache_path after resolving links (/tmp -> /private/tmp): without the real path
// it falls back to in-memory storage and nothing persists.
std::string RealPath(const std::string& path) {
  char buf[PATH_MAX];
  return realpath(path.c_str(), buf) ? std::string(buf) : path;
}

}  // namespace

#pragma mark - NSApplication

// CEF on macOS needs an NSApplication implementing CefAppProtocol.
@interface PBHApplication : NSApplication <CefAppProtocol> {
  BOOL handlingSendEvent_;
}
@end

@implementation PBHApplication
- (BOOL)isHandlingSendEvent {
  return handlingSendEvent_;
}
- (void)setHandlingSendEvent:(BOOL)handlingSendEvent {
  handlingSendEvent_ = handlingSendEvent;
}
- (void)sendEvent:(NSEvent*)event {
  CefScopedSendingEvent scoper;
  [super sendEvent:event];
}
@end

int main(int argc, char* argv[]) {
  pbh::HostArgs args;
  if (!pbh::ParseArgs(argc, argv, &args)) {
    Log("usage: Percolator Browser Host --socket <path> --profile <absolute dir> --token-fd <n>");
    return pbh::kExitUsage;
  }
  // Never run the helpers unsandboxed or web content in this process (#343; HostApp re-checks the parsed command line).
  if (std::string forbidden = pbh::FirstForbiddenArg(argc, argv); !forbidden.empty()) {
    Log("refusing --%s: the helpers always run sandboxed", forbidden.c_str());
    return pbh::kExitUsage;
  }
  // Before anything else starts a process: CEF helpers must never see the descriptor (ReadToken closes it).
  std::optional<std::string> token = pbh::ReadToken(args.token_fd);
  if (!token) {
    Log("no valid startup token on fd %d", args.token_fd);
    return pbh::kExitUsage;
  }
  std::string dir_error;
  if (!pbh::SocketDirIsOurs(args.socket, &dir_error)) {  // before the lock file is created beside the socket
    Log("%s", dir_error.c_str());
    return pbh::kExitUsage;
  }
  int lock_fd = -1;  // held (never closed, never unlinked) for the process lifetime
  std::string lock_error;
  switch (pbh::LockInstance(args.socket, &lock_fd, &lock_error)) {
    case pbh::LockResult::Locked:
      break;
    case pbh::LockResult::Held:
      Log("%s", lock_error.c_str());
      return pbh::kExitLocked;
    case pbh::LockResult::Error:
      Log("%s", lock_error.c_str());
      return 1;
  }
  signal(SIGPIPE, SIG_IGN);
  if (!pbh::PrepareProfile(args.profile)) return 1;
  args.profile = RealPath(args.profile);
  CefScopedLibraryLoader loader;
  if (!loader.LoadInMain()) {
    Log("cannot load the CEF framework");
    return 1;
  }
  CefMainArgs main_args(argc, argv);
  @autoreleasepool {
    BlockNotificationCenter();  // before NSApp and CefInitialize
    [PBHApplication sharedApplication];
    // Never activated, never frontmost: a Prohibited (background-only, LSBackgroundOnly) app can't be activated by
    // anyone, so being launched can't take focus. Input never needs activation (replayed into Chromium's view; the
    // tab window's key state is spoofed, shadow_window.h).
    NSApp.activationPolicy = NSApplicationActivationPolicyProhibited;
    Log("start (activation policy %ld, 2 = prohibited)", static_cast<long>(NSApp.activationPolicy));

    // Process lifetime, like gHost. nullptr = host without Team ID (signature step skipped, logged once).
    pbh::PeerVerifier* verifier = pbh::MakeCodeSignatureVerifier().release();
    gHost = new Host(std::move(*token), verifier, args.native_timeout);
    std::string error;
    if (!gHost->server().Bind(args.socket, &error)) {  // before CEF threads exist (umask)
      Log("socket: %s", error.c_str());
      return 1;
    }

    CefSettings settings;  // no_sandbox stays false: helpers run sandboxed (#343, helper.cc)
    // Name our own bundle and framework: nested in Percolator.app, Chromium would otherwise take the outer app for
    // its bundle and fail to start.
    NSString* bundle = NSBundle.mainBundle.bundlePath;
    CefString(&settings.main_bundle_path) = bundle.UTF8String;
    CefString(&settings.framework_dir_path) =
        [bundle stringByAppendingPathComponent:@"Contents/Frameworks/Chromium Embedded Framework.framework"].UTF8String;
    settings.log_severity = LOGSEVERITY_WARNING;
    // Persistent profile (cookies incl. session cookies, local storage).
    CefString(&settings.root_cache_path) = args.profile;
    CefString(&settings.cache_path) = args.profile + "/Default";
    settings.persist_session_cookies = true;
    CefRefPtr<pbh::HostApp> app = new pbh::HostApp([] { gHost->OnContextInitialized(); });
    if (!CefInitialize(main_args, settings, app, nullptr)) {
      Log("CefInitialize failed (%d)", CefGetExitCode());
      gHost->server().Close();
      return CefGetExitCode() ? CefGetExitCode() : 1;
    }

    // One small H.264 frame before any real encode (encoder.h: the first VideoToolbox session must not be HEVC, and
    // the first real frame skips the encoder service start-up). 0.4-0.6 s in the spike: never on the main thread
    // (every page runs on it). Watchdog: logged when it has not finished after 5 s.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
      double secs = PBHEncoderWarmUp();
      gWarmed = true;
      Log("encoder warm-up %.1f ms", secs * 1000);
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * static_cast<int64_t>(NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      if (!gWarmed) Log("encoder warm-up still running after 5 s (VideoToolbox stuck?)");
    });

    StartStallWatch();

    // SIGTERM/SIGINT: close browsers cleanly, flush cookies, leave the message loop.
    int sigs[2] = {SIGTERM, SIGINT};
    for (int i = 0; i < 2; i++) {
      signal(sigs[i], SIG_IGN);
      gSignalSources[i] =
          dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, static_cast<uintptr_t>(sigs[i]), 0, dispatch_get_main_queue());
      const char* name = sigs[i] == SIGTERM ? "SIGTERM" : "SIGINT";
      dispatch_source_set_event_handler(gSignalSources[i], ^{
        gHost->Quit(name);
      });
      dispatch_resume(gSignalSources[i]);
    }

    // Should never fire (Prohibited policy, windows that can't become key): logged so a regression shows.
    for (NSNotificationName n in @[ NSApplicationDidBecomeActiveNotification, NSApplicationDidResignActiveNotification ]) {
      [NSNotificationCenter.defaultCenter addObserverForName:n
                                                      object:nil
                                                       queue:NSOperationQueue.mainQueue
                                                  usingBlock:^(NSNotification* note) {
                                                    Log("UNEXPECTED %s", note.name.UTF8String);
                                                  }];
    }

    gHost->server().Start({
        .on_owner_connected = [] { gHost->OnOwnerConnected(); },
        .on_request = [](const pbh::Request& r) { gHost->OnRequest(r); },
        .on_owner_lost = [](const char* why) { gHost->Quit(why); },
        .on_auth_exhausted = [] { gHost->Quit("too many failed authentications"); },
        .on_media_ready = [] { Log("media: connection ready"); },
        .on_media_control = [](const pbh::Request& r) { gHost->OnMediaControl(r); },
        .on_media_lost = [](const char* why) { gHost->OnMediaLost(why); },
    });
    gHost->ArmOwnerWait();

    CefRunMessageLoop();
    gHost->server().Close();
    CefShutdown();
    Log("exit");
  }
  return 0;
}
