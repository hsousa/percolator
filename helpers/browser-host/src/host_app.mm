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

std::vector<std::string> Strs(const std::vector<CefString>& v) {
  std::vector<std::string> out;
  for (const CefString& s : v) out.push_back(s.ToString());
  return out;
}

// native_ui.h mirrors these CEF 156 values (pure units can't include CEF).
static_assert(MENU_ID_PRINT == kMenuIdPrint && MENU_ID_VIEW_SOURCE == kMenuIdViewSource);
static_assert(MENU_ID_USER_FIRST == kMenuIdOpenLinkNewTab && kMenuIdCopyLink < MENU_ID_USER_LAST);
static_assert(CEF_WOD_NEW_FOREGROUND_TAB == kWodNewForegroundTab && CEF_WOD_NEW_BACKGROUND_TAB == kWodNewBackgroundTab &&
              CEF_WOD_NEW_POPUP == kWodNewPopup && CEF_WOD_NEW_WINDOW == kWodNewWindow);
static_assert(CEF_PERMISSION_TYPE_CAMERA_STREAM == 1 << 2 && CEF_PERMISSION_TYPE_LOCAL_FONTS == 1 << 7 &&
              CEF_PERMISSION_TYPE_GEOLOCATION == 1 << 8 && CEF_PERMISSION_TYPE_MIC_STREAM == 1 << 12 &&
              CEF_PERMISSION_TYPE_NOTIFICATIONS == 1 << 15 && CEF_PERMISSION_TYPE_AMBIENT_LOGIN == 1 << 29);
static_assert(CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE == 1 && CEF_MEDIA_PERMISSION_DEVICE_VIDEO_CAPTURE == 2 &&
              CEF_MEDIA_PERMISSION_DESKTOP_AUDIO_CAPTURE == 4 && CEF_MEDIA_PERMISSION_DESKTOP_VIDEO_CAPTURE == 8);

}  // namespace

PageClient::PageClient(std::string tab_id, Origin origin, EventSink* sink, PageObserver* observer)
    : tab_id_(std::move(tab_id)), origin_(origin), sink_(sink), observer_(observer) {}

class RequestGuard : public CefResourceRequestHandler {
 public:
  RequestGuard(CefRefPtr<PageClient> client, std::string initiator, std::string allowed)
      : client_(client), initiator_(std::move(initiator)), chain_(std::move(allowed)) {}

  ReturnValue OnBeforeResourceLoad(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefRequest> request,
                                   CefRefPtr<CefCallback>) override {
    if (request->GetResourceType() == RT_MAIN_FRAME) {  // OnBeforeBrowse, which doesn't see the initiator
      return client_->BlockForeignMainFrame(Str(request->GetURL()), initiator_) ? RV_CANCEL : RV_CONTINUE;
    }
    return client_->BlockResource(chain_, Str(request->GetURL()), "load") ? RV_CANCEL : RV_CONTINUE;
  }

  // A blocked redirect target is replaced by a URL Chromium refuses before any socket (port 0 = ERR_UNSAFE_PORT).
  void OnResourceRedirect(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefRequest> request,
                          CefRefPtr<CefResponse>, CefString& new_url) override {
    if (request->GetResourceType() == RT_MAIN_FRAME) return;
    if (client_->BlockResource(chain_, Str(new_url), "redirect")) new_url = "http://0.0.0.0:0/";
  }

 private:
  CefRefPtr<PageClient> client_;
  const std::string initiator_;
  RequestChain chain_;  // IO thread
  IMPLEMENT_REFCOUNTING(RequestGuard);
};

CefRefPtr<CefResourceRequestHandler> PageClient::GetResourceRequestHandler(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                                                                           CefRefPtr<CefRequest>, bool, bool,
                                                                           const CefString& request_initiator, bool&) {
  std::string initiator = Str(request_initiator);
  std::string allowed;
  {
    std::lock_guard<std::mutex> lock(origin_mutex_);
    allowed = AllowedForInitiator(initiator, origin_.page_key(), origin_.next_key());
  }
  return new RequestGuard(this, initiator, allowed);
}

bool PageClient::BlockForeignMainFrame(const std::string& url, const std::string& initiator) {
  if (!ForeignMainFrame(url, initiator, origin())) return false;
  Log("tab %s: main-frame request blocked (local-network, foreign initiator): %s", tab_id_.c_str(),
      Clip(url, 200).c_str());
  return true;
}

// Logged (first 20 per tab, then every 1000th), never an event: a page can issue these in a loop.
bool PageClient::BlockResource(RequestChain& chain, const std::string& url, const char* when) {
  Origin o = origin();
  Verdict v = chain.Check(url, o);
  if (v == Verdict::Allow) return false;
  uint64_t n = ++blocked_resources_;
  if (n <= 20 || n % 1000 == 0) {
    Log("tab %s: resource %s blocked (%s, origin %s, #%llu): %s", tab_id_.c_str(), when, VerdictReason(v),
        OriginName(o), static_cast<unsigned long long>(n), Clip(url, 200).c_str());
  }
  return true;
}

bool PageClient::OnBeforePopup(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, int, const CefString& target_url,
                               const CefString&, WindowOpenDisposition disposition, bool user_gesture, const CefPopupFeatures&,
                               CefWindowInfo&, CefRefPtr<CefClient>&, CefBrowserSettings&,
                               CefRefPtr<CefDictionaryValue>&, bool*) {
  // Never a window of this background process: cancelled, the URL handed to the daemon (it decides; opening it means
  // a nav request, classified again). A Cmd-clicked target=_blank link comes as a background tab.
  EmitPopup(Str(target_url), frame ? Str(frame->GetURL()) : "", origin(), user_gesture,
            LinkOpenFor(disposition) == LinkOpen::Background);
  return true;
}

bool PageClient::OnOpenURLFromTab(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, const CefString& target_url,
                                  WindowOpenDisposition disposition, bool user_gesture) {
  LinkOpen to = LinkOpenFor(disposition);
  if (to == LinkOpen::Here) return false;
  EmitPopup(Str(target_url), frame ? Str(frame->GetURL()) : "", origin(), user_gesture, to == LinkOpen::Background);
  return true;
}

void PageClient::EmitPopup(const std::string& url, const std::string& opener, Origin from, bool gesture, bool background) {
  // `origin`: who drove the opener, so the daemon's new tab loads under the same rules.
  StringMap data = PopupEventData(url, from, AllowedForInitiator(opener, page_key()), gesture, background);
  auto blocked = data.find("blocked");
  Log("tab %s: popup cancelled (%s%s)%s", tab_id_.c_str(), blocked == data.end() ? "reported" : "blocked: ",
      blocked == data.end() ? "" : blocked->second.c_str(), background ? " background" : "");
  sink_->Emit("popup", tab_id_, data);
}

void PageClient::OnAfterCreated(CefRefPtr<CefBrowser> browser) {
  if (observer_) observer_->OnAfterCreated(browser);
}

bool PageClient::DoClose(CefRefPtr<CefBrowser> browser) { return observer_ ? observer_->DoClose(browser) : false; }

void PageClient::OnBeforeClose(CefRefPtr<CefBrowser> browser) {
  if (observer_) observer_->OnBeforeClose(browser);
  ReleaseRegistry();
}

void PageClient::ReleaseRegistry() {
  if (registry_released_) return;
  registry_released_ = true;
  BrowserRegistry::Removed();
}

bool PageClient::OnBeforeBrowse(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                                CefRefPtr<CefRequest> request, bool, bool is_redirect) {
  // Chromium's canonical URL: the authoritative check (the nav input is checked too, by the tab, before LoadURL).
  std::string url = Str(request->GetURL());
  bool main = frame && frame->IsMain();
  Origin o;
  std::string allowed;
  if (main) {
    bool blank = initial_blank_ && !is_redirect && url == "about:blank";
    initial_blank_ = false;
    if (blank) return false;
    std::lock_guard<std::mutex> lock(origin_mutex_);
    // A pending nav/history origin applies here.
    o = origin_.OnNavigationStart(is_redirect, !is_redirect && Str(frame->GetURL()) == url, url);
    allowed = origin_.allowed();
  } else {
    o = origin();
    allowed = page_key();
  }
  // Sub-frames: only where an http(s) frame may reach (about:blank/srcdoc/data/blob frames are the page's own).
  Verdict v = main || IsHttpScheme(url) ? ClassifyUrl(url, o, allowed) : Verdict::Allow;
  // Inspector surface: the bundled frontend is its only main-frame document (ClassifyUrl refuses devtools: for tabs).
  if (inspector_) v = main ? InspectorNavVerdict(url) : (IsHttpScheme(url) ? ClassifyUrl(url, Origin::Person) : Verdict::Allow);
  if (v == Verdict::Allow) {
    if (main && !is_redirect && observer_) observer_->OnNavigationStarted(url);
    return false;
  }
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
  // An inspector surface's own URL holds its bridge secret in the query: never in an event (#415).
  std::string shown = inspector_ ? UrlWithoutQuery(url) : url;
  sink_->Emit("dialog", tab_id_, {{"type", kind}, {"message", Clip(message, 1024)}, {"url", ClipEventUrl(shown)}, {"action", action}});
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

// Device/site permissions (#344): to the tab's viewer, else denied. Nothing is auto-granted host-side.
// Media: kept deny-by-policy / viewer, but a page's getUserMedia never reaches it in CEF 156 (measured, spike #344):
// not testable from a page.
bool PageClient::OnRequestMediaAccessPermission(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame>,
                                                const CefString& requesting_origin, uint32_t requested_permissions,
                                                CefRefPtr<CefMediaAccessCallback> callback) {
  if (observer_ && observer_->OnMediaAccess(browser, Str(requesting_origin), requested_permissions, callback)) return true;
  Log("tab %s: media access denied (0x%x)", tab_id_.c_str(), requested_permissions);
  callback->Cancel();
  return true;
}

bool PageClient::OnShowPermissionPrompt(CefRefPtr<CefBrowser> browser, uint64_t prompt_id,
                                        const CefString& requesting_origin, uint32_t requested_permissions,
                                        CefRefPtr<CefPermissionPromptCallback> callback) {
  if (observer_ && observer_->OnPermissionPrompt(browser, prompt_id, Str(requesting_origin), requested_permissions, callback)) {
    return true;
  }
  // Dismissed, not denied: CEF stores a DENY for the origin (measured CEF 156: no later prompt reaches the host), which
  // would refuse the viewer's own prompt once one is attached.
  Log("tab %s: permission dismissed (0x%x)", tab_id_.c_str(), requested_permissions);
  callback->Continue(CEF_PERMISSION_RESULT_DISMISS);
  return true;
}

void PageClient::OnDismissPermissionPrompt(CefRefPtr<CefBrowser> browser, uint64_t prompt_id,
                                           cef_permission_request_result_t) {
  if (observer_) observer_->OnPermissionDismissed(browser, prompt_id);
}

// File choosers (#344): to the tab's viewer, else cancelled. Never a panel of this background host.
bool PageClient::OnFileDialog(CefRefPtr<CefBrowser> browser, FileDialogMode mode, const CefString& title,
                              const CefString& default_file_path, const std::vector<CefString>& accept_filters,
                              const std::vector<CefString>& accept_extensions, const std::vector<CefString>&,
                              CefRefPtr<CefFileDialogCallback> callback) {
  FileMode m = mode == FILE_DIALOG_OPEN_MULTIPLE ? FileMode::Multiple
               : mode == FILE_DIALOG_OPEN_FOLDER ? FileMode::Folder
               : mode == FILE_DIALOG_SAVE        ? FileMode::Save
                                                 : FileMode::Open;
  if (observer_ && observer_->OnFileDialog(browser, m, Str(title), Str(default_file_path), Strs(accept_filters),
                                           Strs(accept_extensions), callback)) {
    return true;
  }
  Log("tab %s: file chooser cancelled", tab_id_.c_str());
  callback->Cancel();
  return true;
}

// No print handler and no view-source window in this background host (#344).
void PageClient::OnBeforeContextMenu(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefContextMenuParams>,
                                     CefRefPtr<CefMenuModel> model) {
  model->Remove(kMenuIdPrint);
  model->Remove(kMenuIdViewSource);
}

// Context menus (#344): to the tab's viewer, else cancelled. Never Chromium's own menu.
bool PageClient::RunContextMenu(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame>, CefRefPtr<CefContextMenuParams> params,
                                CefRefPtr<CefMenuModel> model, CefRefPtr<CefRunContextMenuCallback> callback) {
  if (observer_ && observer_->RunContextMenu(browser, params, model, callback)) return true;
  callback->Cancel();
  return true;
}

void PageClient::OnTitleChange(CefRefPtr<CefBrowser> browser, const CefString& title) {
  if (observer_) observer_->OnTitleChange(browser, title);
}

void PageClient::OnFaviconURLChange(CefRefPtr<CefBrowser> browser, const std::vector<CefString>& icon_urls) {
  if (!observer_) return;
  std::vector<std::string> urls;
  urls.reserve(icon_urls.size());
  for (const CefString& u : icon_urls) urls.push_back(Str(u));
  observer_->OnFaviconURLChange(browser, urls);
}

void PageClient::OnAddressChange(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, const CefString& url) {
  if (observer_) observer_->OnAddressChange(browser, frame, url);
}

void PageClient::OnStatusMessage(CefRefPtr<CefBrowser> browser, const CefString& value) {
  if (observer_) observer_->OnStatusMessage(browser, value);
}

bool PageClient::OnCursorChange(CefRefPtr<CefBrowser> browser, CefCursorHandle, cef_cursor_type_t type,
                                const CefCursorInfo&) {
  return observer_ ? observer_->OnCursorChange(browser, type) : false;
}

// Main-frame commit: the origin of the navigation that committed becomes the tab's.
void PageClient::OnLoadStart(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, TransitionType transition) {
  if (!frame || !frame->IsMain()) return;
  std::string url = Str(frame->GetURL());
  {
    std::lock_guard<std::mutex> lock(origin_mutex_);
    origin_.OnCommit(url);
  }
  if (observer_) observer_->OnCommitted((static_cast<unsigned>(transition) & TT_FORWARD_BACK_FLAG) != 0);
}

// A failed load commits an error page without an OnLoadStart. ERR_ABORTED commits nothing.
void PageClient::OnLoadError(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, ErrorCode code, const CefString&, const CefString&) {
  if (frame && frame->IsMain() && code != ERR_ABORTED && observer_) observer_->OnCommitted(false);
}

bool PageClient::GetAudioParameters(CefRefPtr<CefBrowser>, CefAudioParameters&) {
  if (observer_) observer_->OnAudible();
  return false;
}

void PageClient::OnLoadingStateChange(CefRefPtr<CefBrowser> browser, bool is_loading, bool can_go_back,
                                      bool can_go_forward) {
  if (observer_) observer_->OnLoadingStateChange(browser, is_loading, can_go_back, can_go_forward);
}

void PageClient::OnFindResult(CefRefPtr<CefBrowser> browser, int, int count, const CefRect&, int active, bool final) {
  if (observer_) observer_->OnFindResult(browser, count, active, final);
}

bool PageClient::OnKeyEvent(CefRefPtr<CefBrowser> browser, const CefKeyEvent& event, CefEventHandle os_event) {
  return observer_ ? observer_->OnKeyEvent(browser, event, os_event) : false;
}

}  // namespace pbh
