#include "host_app.h"

#import <Foundation/Foundation.h>
#include <unistd.h>


#include "include/cef_command_line.h"
#include "include/wrapper/cef_helpers.h"
#include "activity_counter.h"
#include "args.h"
#include "launch_switches.h"
#include "log.h"

namespace pbh {

#pragma mark - HostApp

HostApp::HostApp(std::function<void()> on_context_initialized)
    : on_context_initialized_(std::move(on_context_initialized)) {}

namespace {
class CefSwitchTarget : public SwitchTarget {
 public:
  explicit CefSwitchTarget(CefRefPtr<CefCommandLine> cl) : cl_(std::move(cl)) {}
  bool Has(const std::string& name) const override { return cl_->HasSwitch(name); }
  std::string Value(const std::string& name) const override { return cl_->GetSwitchValue(name).ToString(); }
  void Append(const std::string& name) override { cl_->AppendSwitch(name); }
  void AppendValue(const std::string& name, const std::string& value) override {
    cl_->AppendSwitchWithValue(name, value);
  }

 private:
  CefRefPtr<CefCommandLine> cl_;
};
}  // namespace

void HostApp::OnBeforeCommandLineProcessing(const CefString&, CefRefPtr<CefCommandLine> cl) {
  CefSwitchTarget target(cl);
  // Second layer behind main.mm's argv check (#343): whatever spelling Chromium parsed, the browser process command
  // line (copied into the helpers') never carries a sandbox-off switch. Too late for a clean refusal: exit at once.
  if (std::string forbidden = FirstForbiddenSwitch(target); !forbidden.empty()) {
    Log("refusing --%s: the helpers always run sandboxed", forbidden.c_str());
    _exit(kExitUsage);
  }
  ApplyLaunchSwitches(target);
}

void HostApp::OnContextInitialized() {
  CEF_REQUIRE_UI_THREAD();
  if (on_context_initialized_) on_context_initialized_();
}

#pragma mark - BrowserRegistry

namespace {
id<NSObject> gActivity;
std::function<void()> gOnEmpty;
// App Nap would throttle a background-only app's pages to a crawl (spike: 60 fps locked only with this held).
ActivityCounter gCounter(
    [] {
      gActivity = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep
                                                               reason:@"live browser tabs"];
    },
    [] {
      if (gActivity) [NSProcessInfo.processInfo endActivity:gActivity];
      gActivity = nil;
    });
}  // namespace

namespace BrowserRegistry {

void Added() { gCounter.Added(); }

void Removed() {
  if (gCounter.Removed() && gOnEmpty) gOnEmpty();
}

int Live() { return gCounter.Live(); }

bool ActivityHeld() { return gCounter.Held(); }

void SetOnEmpty(std::function<void()> fn) { gOnEmpty = std::move(fn); }

}  // namespace BrowserRegistry

#pragma mark - PageClient

namespace {

std::string Str(const CefString& s) { return s.ToString(); }

const char* OriginName(Origin o) { return o == Origin::Agent ? "agent" : "person"; }

}  // namespace

PageClient::PageClient(std::string tab_id, Origin origin, EventSink* sink, PageObserver* observer)
    : tab_id_(std::move(tab_id)), origin_(origin), sink_(sink), observer_(observer) {}

CefRefPtr<CefResourceRequestHandler> PageClient::GetResourceRequestHandler(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                                                                           CefRefPtr<CefRequest>, bool, bool,
                                                                           const CefString&, bool&) {
  return this;
}

// Logged (first 20 per tab, then every 1000th), never an event: a page can issue these in a loop.
bool PageClient::BlockResource(const std::string& url, const char* when) {
  Origin o = origin();
  Verdict v = SubresourceVerdict(url, o);
  if (v == Verdict::Allow) return false;
  uint64_t n = ++blocked_resources_;
  if (n <= 20 || n % 1000 == 0) {
    Log("tab %s: resource %s blocked (%s, origin %s, #%llu): %s", tab_id_.c_str(), when, VerdictReason(v),
        OriginName(o), static_cast<unsigned long long>(n), Clip(url, 200).c_str());
  }
  return true;
}

CefResourceRequestHandler::ReturnValue PageClient::OnBeforeResourceLoad(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                                                                        CefRefPtr<CefRequest> request,
                                                                        CefRefPtr<CefCallback>) {
  if (request->GetResourceType() == RT_MAIN_FRAME) return RV_CONTINUE;  // OnBeforeBrowse
  return BlockResource(Str(request->GetURL()), "load") ? RV_CANCEL : RV_CONTINUE;
}

// A blocked redirect target is replaced by a URL Chromium refuses before any socket (port 0 = ERR_UNSAFE_PORT).
void PageClient::OnResourceRedirect(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefRequest> request,
                                    CefRefPtr<CefResponse>, CefString& new_url) {
  if (request->GetResourceType() == RT_MAIN_FRAME) return;
  if (BlockResource(Str(new_url), "redirect")) new_url = "http://0.0.0.0:0/";
}

bool PageClient::OnBeforePopup(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, int, const CefString& target_url,
                               const CefString&, WindowOpenDisposition, bool user_gesture, const CefPopupFeatures&,
                               CefWindowInfo&, CefRefPtr<CefClient>&, CefBrowserSettings&,
                               CefRefPtr<CefDictionaryValue>&, bool*) {
  // Never a window of this background process: cancelled, the URL handed to the daemon (it decides; opening it means
  // a nav request, classified again).
  std::string url = Str(target_url);
  Verdict v = ClassifyUrl(url, origin());
  StringMap data{{"url", ClipEventUrl(url)}, {"gesture", user_gesture ? "true" : "false"}};
  if (v != Verdict::Allow) data["blocked"] = VerdictReason(v);
  Log("tab %s: popup cancelled (%s%s)", tab_id_.c_str(), v == Verdict::Allow ? "reported" : "blocked: ",
      v == Verdict::Allow ? "" : VerdictReason(v));
  sink_->Emit("popup", tab_id_, data);
  return true;
}

void PageClient::OnAfterCreated(CefRefPtr<CefBrowser> browser) {
  if (observer_) observer_->OnAfterCreated(browser);
}

bool PageClient::DoClose(CefRefPtr<CefBrowser> browser) { return observer_ ? observer_->DoClose(browser) : false; }

void PageClient::OnBeforeClose(CefRefPtr<CefBrowser> browser) {
  if (observer_) observer_->OnBeforeClose(browser);
  BrowserRegistry::Removed();
}

bool PageClient::OnBeforeBrowse(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                                CefRefPtr<CefRequest> request, bool, bool is_redirect) {
  // Chromium's canonical URL: the authoritative check (the nav input is checked too, by the tab, before LoadURL).
  std::string url = Str(request->GetURL());
  bool main = frame && frame->IsMain();
  Origin o;
  if (main) {
    bool blank = initial_blank_ && !is_redirect && url == "about:blank";
    initial_blank_ = false;
    if (blank) return false;
    std::lock_guard<std::mutex> lock(origin_mutex_);
    o = origin_.OnNavigationStart(is_redirect);  // a pending nav/history origin applies here
  } else {
    o = origin();
  }
  // Sub-frames: only where an http(s) frame may reach (about:blank/srcdoc/data/blob frames are the page's own).
  Verdict v = main || IsHttpScheme(url) ? ClassifyUrl(url, o) : Verdict::Allow;
  if (v == Verdict::Allow) return false;
  Log("tab %s: %s%s navigation blocked (%s, origin %s)", tab_id_.c_str(), main ? "main-frame" : "sub-frame",
      is_redirect ? " redirect" : "", VerdictReason(v), OriginName(o));
  if (observer_) observer_->OnNavigationBlocked(browser, url, v, is_redirect);
  return true;
}

void PageClient::OnRenderProcessTerminated(CefRefPtr<CefBrowser> browser, TerminationStatus status, int error_code,
                                           const CefString& error_string) {
  Log("tab %s: renderer terminated (status %d, code %d)", tab_id_.c_str(), static_cast<int>(status), error_code);
  if (observer_) observer_->OnRenderProcessTerminated(browser, status, error_code, error_string);
}

void PageClient::ReportDialog(const char* kind, const std::string& message, const std::string& url,
                              const char* action) {
  Log("tab %s: js %s answered (%s)", tab_id_.c_str(), kind, action);
  sink_->Emit("dialog", tab_id_, {{"type", kind}, {"message", Clip(message, 1024)}, {"url", ClipEventUrl(url)}, {"action", action}});
}

// alert/confirm/prompt/beforeunload: never a native dialog (a window of this background app on the person's screen,
// and the page would wait on it). Answered at once, as if dismissed: alert accepted, confirm false, prompt
// cancelled, leaving allowed. Reported so a viewer can show its own UI.
bool PageClient::OnJSDialog(CefRefPtr<CefBrowser>, const CefString& origin_url, JSDialogType type,
                            const CefString& message, const CefString&, CefRefPtr<CefJSDialogCallback> callback,
                            bool& suppress_message) {
  suppress_message = false;
  const char* kind = type == JSDIALOGTYPE_ALERT ? "alert" : type == JSDIALOGTYPE_CONFIRM ? "confirm" : "prompt";
  const char* action = type == JSDIALOGTYPE_ALERT ? "accepted" : type == JSDIALOGTYPE_CONFIRM ? "rejected" : "cancelled";
  ReportDialog(kind, Str(message), Str(origin_url), action);
  callback->Continue(type == JSDIALOGTYPE_ALERT, CefString());
  return true;
}

bool PageClient::OnBeforeUnloadDialog(CefRefPtr<CefBrowser> browser, const CefString& message, bool is_reload,
                                      CefRefPtr<CefJSDialogCallback> callback) {
  CefRefPtr<CefFrame> frame = browser->GetMainFrame();
  ReportDialog(is_reload ? "beforeunload-reload" : "beforeunload", Str(message), frame ? Str(frame->GetURL()) : "",
               "leave");
  callback->Continue(true, CefString());
  return true;
}

bool PageClient::CanDownload(CefRefPtr<CefBrowser>, const CefString& url, const CefString&) {
  Log("tab %s: download cancelled", tab_id_.c_str());
  sink_->Emit("download.cancelled", tab_id_, {{"url", ClipEventUrl(Str(url))}});
  return false;
}

bool PageClient::OnRequestMediaAccessPermission(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, const CefString&,
                                                uint32_t requested_permissions,
                                                CefRefPtr<CefMediaAccessCallback> callback) {
  Log("tab %s: media access denied (0x%x)", tab_id_.c_str(), requested_permissions);
  callback->Cancel();
  return true;
}

bool PageClient::OnShowPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t, const CefString&,
                                        uint32_t requested_permissions,
                                        CefRefPtr<CefPermissionPromptCallback> callback) {
  Log("tab %s: permission denied (0x%x)", tab_id_.c_str(), requested_permissions);
  callback->Continue(CEF_PERMISSION_RESULT_DENY);
  return true;
}

bool PageClient::OnFileDialog(CefRefPtr<CefBrowser>, FileDialogMode, const CefString&, const CefString&,
                              const std::vector<CefString>&, const std::vector<CefString>&,
                              const std::vector<CefString>&, CefRefPtr<CefFileDialogCallback> callback) {
  Log("tab %s: file chooser cancelled", tab_id_.c_str());  // #344: route through the viewer
  callback->Cancel();
  return true;
}

void PageClient::OnBeforeContextMenu(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefContextMenuParams>,
                                     CefRefPtr<CefMenuModel> model) {
  model->Clear();  // no native menu from the host (#344)
}

void PageClient::OnTitleChange(CefRefPtr<CefBrowser> browser, const CefString& title) {
  if (observer_) observer_->OnTitleChange(browser, title);
}

void PageClient::OnAddressChange(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, const CefString& url) {
  if (observer_) observer_->OnAddressChange(browser, frame, url);
}

bool PageClient::OnCursorChange(CefRefPtr<CefBrowser> browser, CefCursorHandle, cef_cursor_type_t type,
                                const CefCursorInfo&) {
  return observer_ ? observer_->OnCursorChange(browser, type) : false;
}

// Main-frame commit: the origin of the navigation that committed becomes the tab's.
void PageClient::OnLoadStart(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, TransitionType) {
  if (!frame || !frame->IsMain()) return;
  std::lock_guard<std::mutex> lock(origin_mutex_);
  origin_.OnCommit();
}

void PageClient::OnLoadingStateChange(CefRefPtr<CefBrowser> browser, bool is_loading, bool can_go_back,
                                      bool can_go_forward) {
  if (observer_) observer_->OnLoadingStateChange(browser, is_loading, can_go_back, can_go_forward);
}

bool PageClient::OnKeyEvent(CefRefPtr<CefBrowser> browser, const CefKeyEvent& event, CefEventHandle os_event) {
  return observer_ ? observer_->OnKeyEvent(browser, event, os_event) : false;
}

}  // namespace pbh
