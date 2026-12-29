// CEF browser-process app and the per-tab client base (#322). UI thread only unless noted.
// - HostApp: command-line switches (no LAN traffic, no notifications, mock keychain, never treated as hidden) and
//   the context-initialised hook.
// - BrowserRegistry: live browser count (ActivityCounter); holds one App Nap-off activity while any browser lives;
//   the shell's quit waits for it to reach zero.
// - PageClient: one per tab (tab.mm creates it with the tab's id). Owns everything a page may ask the host for:
//   navigation policy (pbh::ClassifyUrl on Chromium's canonical URL in OnBeforeBrowse incl. redirects, and
//   OnBeforePopup; subresources/WebSockets in OnBeforeResourceLoad, page_rules.h SubresourceVerdict), popups (always
//   cancelled -> `popup` event), JS dialogs (answered here -> `dialog` event), downloads (cancelled ->
//   `download.cancelled` event); context menus, file choosers and permission requests go to the PageObserver (tab.mm:
//   the attached viewer, #344), which declines = policy here (menu cancelled, chooser cancelled, permission dismissed:
//   a DENY is stored for the origin); Print and View Source are removed from every context menu. Tab-specific
//   callbacks go to its PageObserver.
#pragma once

#include <atomic>
#include <mutex>
#include <string>
#include <vector>

#include "include/cef_app.h"
#include "include/cef_client.h"
#include "include/cef_resource_request_handler.h"
#include "native_ui.h"
#include "page_rules.h"
#include "policy.h"
#include "tab_manager.h"

namespace pbh {

class HostApp : public CefApp, public CefBrowserProcessHandler {
 public:
  explicit HostApp(std::function<void()> on_context_initialized);
  CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }
  void OnBeforeCommandLineProcessing(const CefString& process_type, CefRefPtr<CefCommandLine> command_line) override;
  void OnContextInitialized() override;

 private:
  std::function<void()> on_context_initialized_;
  IMPLEMENT_REFCOUNTING(HostApp);
};

// Counted from CreateBrowser (tab.mm, on success) to OnBeforeClose, so a quit during creation waits for it too.
namespace BrowserRegistry {
void Added();
void Removed();
int Live();
// True while the App Nap-off activity is held (any live browser).
bool ActivityHeld();
// Called (UI thread) each time the count drops to zero.
void SetOnEmpty(std::function<void()> fn);
}  // namespace BrowserRegistry

// Tab-side callbacks of a PageClient (implemented by tab.mm). Defaults do nothing.
class PageObserver {
 public:
  virtual ~PageObserver() = default;
  virtual void OnAfterCreated(CefRefPtr<CefBrowser>) {}
  // CEF DoClose: return true to finish the close yourself (a borderless window ignores performClose:).
  virtual bool DoClose(CefRefPtr<CefBrowser>) { return false; }
  virtual void OnBeforeClose(CefRefPtr<CefBrowser>) {}
  virtual void OnTitleChange(CefRefPtr<CefBrowser>, const CefString&) {}
  virtual void OnFaviconURLChange(CefRefPtr<CefBrowser>, const std::vector<std::string>& /*urls*/) {}
  virtual void OnAddressChange(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, const CefString&) {}
  virtual void OnLoadingStateChange(CefRefPtr<CefBrowser>, bool /*loading*/, bool /*back*/, bool /*forward*/) {}
  virtual bool OnCursorChange(CefRefPtr<CefBrowser>, cef_cursor_type_t) { return false; }
  // The status text Chromium would show in its status bar: the hovered or focused link's URL, "" = none.
  virtual void OnStatusMessage(CefRefPtr<CefBrowser>, const CefString&) {}
  virtual bool OnKeyEvent(CefRefPtr<CefBrowser>, const CefKeyEvent&, CefEventHandle) { return false; }
  virtual void OnRenderProcessTerminated(CefRefPtr<CefBrowser>, cef_termination_status_t, int /*error_code*/,
                                         const CefString& /*error*/) {}
  // A main-frame navigation was allowed to start (not a redirect); one committed.
  virtual void OnNavigationStarted(const std::string& /*url*/) {}
  // A new main-frame document (an error page too). `restored`: by Back/Forward, maybe with its state.
  virtual void OnCommitted(bool /*restored*/) {}
  // Progress of the running find (-1 = that number is unchanged).
  virtual void OnFindResult(CefRefPtr<CefBrowser>, int /*count*/, int /*active*/, bool /*final*/) {}
  // The page became audible.
  virtual void OnAudible() {}
  // A navigation the policy cancelled after it started (link click, redirect, canonical form of a nav request).
  virtual void OnNavigationBlocked(CefRefPtr<CefBrowser>, const std::string& /*url*/, Verdict, bool /*redirect*/) {}
  // Native UI (#344). true: the observer took the request and answers it later through the callback; false: the
  // client applies policy at once (menu/chooser cancelled, permission dismissed).
  virtual bool RunContextMenu(CefRefPtr<CefBrowser>, CefRefPtr<CefContextMenuParams>, CefRefPtr<CefMenuModel>,
                              CefRefPtr<CefRunContextMenuCallback>) {
    return false;
  }
  virtual bool OnFileDialog(CefRefPtr<CefBrowser>, FileMode, const std::string& /*title*/,
                            const std::string& /*default_path*/, const std::vector<std::string>& /*filters*/,
                            const std::vector<std::string>& /*extensions*/, CefRefPtr<CefFileDialogCallback>) {
    return false;
  }
  virtual bool OnPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t /*prompt_id*/, const std::string& /*origin*/,
                                  uint32_t /*bits*/, CefRefPtr<CefPermissionPromptCallback>) {
    return false;
  }
  virtual bool OnMediaAccess(CefRefPtr<CefBrowser>, const std::string& /*origin*/, uint32_t /*bits*/,
                             CefRefPtr<CefMediaAccessCallback>) {
    return false;
  }
  // Chromium dismissed a prompt the observer took (navigation, close); also after the observer answered it.
  virtual void OnPermissionDismissed(CefRefPtr<CefBrowser>, uint64_t /*prompt_id*/) {}
};

class PageClient : public CefClient,
                   public CefLifeSpanHandler,
                   public CefRequestHandler,
                   public CefJSDialogHandler,
                   public CefDownloadHandler,
                   public CefPermissionHandler,
                   public CefDialogHandler,
                   public CefContextMenuHandler,
                   public CefDisplayHandler,
                   public CefLoadHandler,
                   public CefAudioHandler,
                   public CefFindHandler,
                   public CefKeyboardHandler {
 public:
  // `sink` must outlive the client; `observer` may be null and is cleared with DetachObserver().
  PageClient(std::string tab_id, Origin origin, EventSink* sink, PageObserver* observer);

  const std::string& tab_id() const { return tab_id_; }
  // Who drives the tab (page_rules.h OriginState): tab.create `origin` (default Person); nav/back/forward/reload
  // `origin` via RequestOrigin (Agent at once, Person from the next main-frame navigation, current once it commits);
  // AgentControl for any `cdp` op. current: subresources, sub-frames, popups, page-initiated navigations. Any thread.
  Origin origin() const {
    std::lock_guard<std::mutex> lock(origin_mutex_);
    return origin_.current();
  }
  // The private host of the committed page ("" = public): what an Agent may also reach (ADR 0024). Any thread.
  std::string page_key() const {
    std::lock_guard<std::mutex> lock(origin_mutex_);
    return origin_.page_key();
  }
  // `url`: the address a nav / tab.create asks for, which an Agent may then reach.
  void RequestOrigin(Origin o, const std::string& url = {}) {
    std::lock_guard<std::mutex> lock(origin_mutex_);
    origin_.Request(o, url);
  }
  void RequestReload(Origin o) {  // RequestOrigin for a reload: an Agent one may re-load the shown address
    std::lock_guard<std::mutex> lock(origin_mutex_);
    origin_.RequestReload(o);
  }
  void AgentControl() {
    std::lock_guard<std::mutex> lock(origin_mutex_);
    origin_.AgentControl();
  }
  // tab.create with no URL: the browser's own about:blank load is allowed once, whatever the origin (the policy
  // refuses about:blank for Agent; it is not a navigation anyone asked for).
  void AllowInitialBlank() { initial_blank_ = true; }
  // A new tab for `url` (page_rules.h PopupEventData): the `popup` event, classified with `from` and the allowance of
  // `opener` (the frame that asked). UI thread.
  void EmitPopup(const std::string& url, const std::string& opener, Origin from, bool gesture, bool background);
  // An inspector surface (#415): main-frame navigations (and redirects) only by InspectorNavVerdict (the bundled
  // frontend), http(s) sub-frames by ClassifyUrl(Person); the origin stays Person (no `cdp` op reaches a surface), so
  // its popups are classified as the person's. Call before CreateBrowser.
  void SetInspectorSurface() { inspector_ = true; }
  void DetachObserver() { observer_ = nullptr; }
  // Give the BrowserRegistry count back before OnBeforeClose (site.clear whose browser never appeared or never
  // closed); once: OnBeforeClose then does not count it again.
  void ReleaseRegistry();
  uint64_t blocked_resources() const { return blocked_resources_; }

  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
  CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }
  CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
  CefRefPtr<CefPermissionHandler> GetPermissionHandler() override { return this; }
  CefRefPtr<CefDialogHandler> GetDialogHandler() override { return this; }
  CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  CefRefPtr<CefAudioHandler> GetAudioHandler() override { return this; }
  CefRefPtr<CefFindHandler> GetFindHandler() override { return this; }
  CefRefPtr<CefKeyboardHandler> GetKeyboardHandler() override { return this; }

  // CefLifeSpanHandler
  bool OnBeforePopup(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int popup_id,
                     const CefString& target_url, const CefString& target_frame_name,
                     WindowOpenDisposition target_disposition, bool user_gesture, const CefPopupFeatures& features,
                     CefWindowInfo& window_info, CefRefPtr<CefClient>& client, CefBrowserSettings& settings,
                     CefRefPtr<CefDictionaryValue>& extra_info, bool* no_javascript_access) override;
  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override;
  bool DoClose(CefRefPtr<CefBrowser> browser) override;
  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override;

  // CefRequestHandler
  bool OnBeforeBrowse(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
                      bool user_gesture, bool is_redirect) override;
  void OnRenderProcessTerminated(CefRefPtr<CefBrowser> browser, TerminationStatus status, int error_code,
                                 const CefString& error_string) override;
  // A link open Chromium routes elsewhere (#1228): middle/Cmd-click (background), Shift-Cmd-click (foreground) become a
  // `popup` (a new tab of the daemon), the navigation cancelled; anything else (LinkOpen::Here) proceeds as before.
  bool OnOpenURLFromTab(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, const CefString& target_url,
                        WindowOpenDisposition target_disposition, bool user_gesture) override;
  // IO thread. One RequestGuard per request: subresources, fetch/XHR, WebSocket handshakes, sub-frame documents, each
  // with its redirects, by RequestChain with the tab's current origin; blocked -> cancelled (logged, no event). Never
  // the main-frame document (OnBeforeBrowse owns it).
  CefRefPtr<CefResourceRequestHandler> GetResourceRequestHandler(CefRefPtr<CefBrowser> browser,
                                                                 CefRefPtr<CefFrame> frame,
                                                                 CefRefPtr<CefRequest> request, bool is_navigation,
                                                                 bool is_download, const CefString& request_initiator,
                                                                 bool& disable_default_handling) override;


  // CefJSDialogHandler
  bool OnJSDialog(CefRefPtr<CefBrowser> browser, const CefString& origin_url, JSDialogType type,
                  const CefString& message, const CefString& default_prompt, CefRefPtr<CefJSDialogCallback> callback,
                  bool& suppress_message) override;
  bool OnBeforeUnloadDialog(CefRefPtr<CefBrowser> browser, const CefString& message, bool is_reload,
                            CefRefPtr<CefJSDialogCallback> callback) override;

  // CefDownloadHandler
  bool CanDownload(CefRefPtr<CefBrowser> browser, const CefString& url, const CefString& request_method) override;

  // CefPermissionHandler
  bool OnRequestMediaAccessPermission(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                                      const CefString& requesting_origin, uint32_t requested_permissions,
                                      CefRefPtr<CefMediaAccessCallback> callback) override;
  bool OnShowPermissionPrompt(CefRefPtr<CefBrowser> browser, uint64_t prompt_id, const CefString& requesting_origin,
                              uint32_t requested_permissions, CefRefPtr<CefPermissionPromptCallback> callback) override;
  void OnDismissPermissionPrompt(CefRefPtr<CefBrowser> browser, uint64_t prompt_id,
                                 cef_permission_request_result_t result) override;

  // CefDialogHandler
  bool OnFileDialog(CefRefPtr<CefBrowser> browser, FileDialogMode mode, const CefString& title,
                    const CefString& default_file_path, const std::vector<CefString>& accept_filters,
                    const std::vector<CefString>& accept_extensions,
                    const std::vector<CefString>& accept_descriptions,
                    CefRefPtr<CefFileDialogCallback> callback) override;

  // CefContextMenuHandler
  void OnBeforeContextMenu(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                           CefRefPtr<CefContextMenuParams> params, CefRefPtr<CefMenuModel> model) override;
  bool RunContextMenu(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefContextMenuParams> params,
                      CefRefPtr<CefMenuModel> model, CefRefPtr<CefRunContextMenuCallback> callback) override;

  // CefDisplayHandler
  void OnTitleChange(CefRefPtr<CefBrowser> browser, const CefString& title) override;
  void OnFaviconURLChange(CefRefPtr<CefBrowser> browser, const std::vector<CefString>& icon_urls) override;
  void OnAddressChange(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, const CefString& url) override;
  void OnStatusMessage(CefRefPtr<CefBrowser> browser, const CefString& value) override;
  bool OnCursorChange(CefRefPtr<CefBrowser> browser, CefCursorHandle cursor, cef_cursor_type_t type,
                      const CefCursorInfo& custom_cursor_info) override;

  // CefLoadHandler
  void OnLoadStart(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, TransitionType transition_type) override;
  void OnLoadingStateChange(CefRefPtr<CefBrowser> browser, bool is_loading, bool can_go_back,
                            bool can_go_forward) override;

  void OnLoadError(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, ErrorCode code, const CefString& text,
                   const CefString& url) override;

  // CefAudioHandler: only asked when the page becomes audible. Always refuses the capture, which would mute the page.
  bool GetAudioParameters(CefRefPtr<CefBrowser> browser, CefAudioParameters& params) override;
  void OnAudioStreamStarted(CefRefPtr<CefBrowser>, const CefAudioParameters&, int) override {}
  void OnAudioStreamPacket(CefRefPtr<CefBrowser>, const float**, int, int64_t) override {}
  void OnAudioStreamStopped(CefRefPtr<CefBrowser>) override {}
  void OnAudioStreamError(CefRefPtr<CefBrowser>, const CefString&) override {}

  // CefFindHandler
  void OnFindResult(CefRefPtr<CefBrowser> browser, int identifier, int count, const CefRect& selection, int active,
                    bool final) override;

  // CefKeyboardHandler
  bool OnKeyEvent(CefRefPtr<CefBrowser> browser, const CefKeyEvent& event, CefEventHandle os_event) override;

 private:
  void ReportDialog(const char* kind, const std::string& message, const std::string& url, const char* action);
  friend class RequestGuard;
  bool BlockResource(RequestChain& chain, const std::string& url, const char* when);
  bool BlockForeignMainFrame(const std::string& url, const std::string& initiator);

  std::string tab_id_;
  mutable std::mutex origin_mutex_;
  OriginState origin_;  // origin_mutex_
  bool initial_blank_ = false;  // UI thread
  bool inspector_ = false;      // set before the browser exists, read-only after
  std::atomic<uint64_t> blocked_resources_{0};
  EventSink* sink_;
  PageObserver* observer_;
  bool registry_released_ = false;  // UI thread
  IMPLEMENT_REFCOUNTING(PageClient);
};

}  // namespace pbh
