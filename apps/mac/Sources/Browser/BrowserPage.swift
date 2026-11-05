import AppKit
import ImageIO
import Observation
import PercolatorClient
import PercolatorProtocol
import WebKit

/// One window's page for one browser tab (#255): the web view (its back/forward history is this window's) and what the
/// toolbar shows. `SceneModel` keeps it while the tab exists. The daemon owns the tab's URL: `follow` loads it when
/// `BrowserSync` says so; this window's own navigations and titles go to `report`, its visits to `visited`.
///
/// A remote host's tab (#259) has a `forwarding`: loopback URLs load through a local forward, and everything the page
/// stores, shows, reports or copies is the original URL (`original` maps what WebKit gives back). Open in Default Browser
/// hands over the forward URL (the lease lasts until `close()`).
@MainActor @Observable
final class BrowserPage {
    let tabID: BrowserTabID
    @ObservationIgnored let webView: BrowserWebView
    /// What a tab shows: the web view plus, while docked, WebKit's inspector, which splits the web view's superview
    /// between the two. The page owns it so the inspector moves with the page between tab and session switches (in a
    /// per-view container it stayed behind and left its share of the page blank).
    @ObservationIgnored let container: BrowserContainerView
    /// Whether WebKit's inspector is open for this page (docked or in its own window).
    private(set) var isInspectorShown = false
    private(set) var title: String?
    private(set) var url: URL?
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isLoading = false
    private(set) var favicon: NSImage?
    private(set) var failure: BrowserLoadFailure?
    /// Bumped to ask the view to focus its address field (⌘L).
    private(set) var addressFocusRequests = 0
    /// While this window's tab drag lasts, what the tab shows instead of its web view (#265, `coverForTabDrag`).
    private(set) var dragCover: BrowserDragCover = .none
    /// The tab's light/dark override in this window (#263); kept across tab switches and region moves with the page.
    private(set) var appearance: BrowserAppearance = .system

    /// How long a drag waits for the page's snapshot before covering it with a plain surface (tests shorten it).
    @ObservationIgnored var dragSnapshotWait: Duration = .milliseconds(120)
    /// Bumped by each `coverForTabDrag`: a snapshot or deadline from an earlier drag is ignored.
    @ObservationIgnored private var dragCoverGeneration = 0
    @ObservationIgnored private var daemonTab: BrowserTab?
    @ObservationIgnored private var sync = BrowserSync()
    @ObservationIgnored private var titles = BrowserTitleCoalescer()
    /// The load `follow` started; its commits (redirects included) and failures are never reported.
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private let delegate = BrowserPageDelegate()
    @ObservationIgnored private let report: @MainActor (BrowserUpdateParams) -> Void
    @ObservationIgnored private let visited: @MainActor (_ url: String, _ title: String?) -> Void
    @ObservationIgnored private let openExternally: @MainActor (URL) -> Void
    /// The tab's leases on its remote host's forwards; nil on This Mac (every URL loads as is).
    @ObservationIgnored private let forwarding: (any BrowserForwarding)?
    /// The remote host's name for failures ("on Studio"), read when a failure shows (a rename since counts); nil on This Mac.
    @ObservationIgnored private let hostName: @MainActor () -> String?
    /// Bumped by each `load`: a forward that arrives after a newer load started is dropped.
    @ObservationIgnored private var loadGeneration = 0

    init(
        tabID: BrowserTabID, dataStore: WKWebsiteDataStore, forwarding: (any BrowserForwarding)? = nil,
        hostName: @escaping @MainActor () -> String? = { nil },
        report: @escaping @MainActor (BrowserUpdateParams) -> Void,
        visited: @escaping @MainActor (_ url: String, _ title: String?) -> Void,
        openExternally: @escaping @MainActor (URL) -> Void
    ) {
        self.tabID = tabID
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        // `_inspector.show` does nothing unless WebKit's developer extras are on (no public key; KVC finds the
        // private `_setDeveloperExtrasEnabled:`, guarded so a WebKit without it never raises).
        if configuration.preferences.responds(to: NSSelectorFromString("_setDeveloperExtrasEnabled:")) {
            configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
        }
        webView = BrowserWebView(frame: .zero, configuration: configuration)
        container = BrowserContainerView(webView: webView)
        // Safari's Develop menu and the page's Inspect Element attach to it.
        webView.isInspectable = true
        webView.allowsBackForwardNavigationGestures = true
        self.report = report
        self.visited = visited
        self.openExternally = openExternally
        self.forwarding = forwarding
        self.hostName = hostName
        delegate.page = self
        webView.navigationDelegate = delegate
        webView.uiDelegate = delegate
        observations = [
            webView.observe(\.title) { [weak self] _, _ in MainActor.assumeIsolated { self?.titleChanged() } },
            webView.observe(\.url) { [weak self] view, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.url = view.url.map { self.original($0) }
                }
            },
            webView.observe(\.canGoBack) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoBack = view.canGoBack } },
            webView.observe(\.canGoForward) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoForward = view.canGoForward } },
            webView.observe(\.isLoading) { [weak self] view, _ in MainActor.assumeIsolated { self?.isLoading = view.isLoading } },
        ]
    }

    /// The daemon's tab arrived or changed: load its URL when `BrowserSync` says this window must.
    func follow(_ tab: BrowserTab?) {
        daemonTab = tab
        guard let tab, sync.receive(tab.url), let target = URL(string: tab.url) else { return }
        load(URLRequest(url: target))
    }

    /// The one way a request is loaded: as is on This Mac, else through its forward (leased now if needed): the same
    /// request (method, body, headers) with only its URL replaced. A forward that can't be had shows a failure under the
    /// original URL; nothing loads this Mac's own localhost instead.
    private func load(_ request: URLRequest) {
        failure = nil
        guard let forwarding, let original = request.url else {
            webView.load(request)
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        Task { [weak self] in
            do {
                let target = try await forwarding.target(for: original)
                guard let self, generation == loadGeneration else { return }
                // A host loopback URL that came back unrewritten would load this Mac's own port (and come straight back
                // through `decidePolicyFor`): never loaded.
                if target == original, case .forward = forwarding.classify(original) {
                    showUnreachable(original)
                    return
                }
                var forwarded = request
                forwarded.url = target
                webView.load(forwarded)
            } catch {
                guard let self, generation == loadGeneration else { return }
                showUnreachable(original)
            }
        }
    }

    private func showUnreachable(_ original: URL) {
        failure = BrowserLoadFailure(
            url: original.absoluteString, title: "Couldn't reach \(hostName() ?? "the host")",
            detail: "The connection to the host's localhost isn't available."
        )
    }

    /// What WebKit's URL stands for: the original loopback URL of a forward, else itself.
    private func original(_ url: URL) -> URL { forwarding?.original(url) ?? url }

    enum ForwardDecision: Equatable { case allow, forward(URL) }

    /// A main-frame navigation to the host's own loopback that has no forward yet must be re-issued through one (a
    /// redirect to `localhost:3000/login`, a typed link); everything else goes on as WebKit has it.
    func forwardDecision(for url: URL) -> ForwardDecision {
        guard let forwarding, case .forward = forwarding.classify(url) else { return .allow }
        return .forward(url)
    }

    /// The navigation delegate cancelled `request` (`forwardDecision`): load it through its forward, as sent (a form
    /// POST keeps its method and body).
    fileprivate func loadForwarded(_ request: URLRequest) { load(request) }

    /// Overrides the page's `prefers-color-scheme` (#263): the web view's own appearance, nil = the window's (System).
    /// WebKit re-evaluates the media query and fires its `change` event without a reload.
    func setAppearance(_ appearance: BrowserAppearance) {
        guard appearance != self.appearance else { return }
        self.appearance = appearance
        webView.appearance = appearance.nsAppearance
    }

    /// The page's tab is gone (or its window): the inspector closes and the forward leases are given back.
    func close() async {
        closeInspector()
        loadGeneration += 1
        await forwarding?.release()
    }

    /// A tab drag began (true) or ended (false) in this window (`SceneModel.beginTabDrag`/`endTabDrag`). Over a loaded
    /// `WKWebView` SwiftUI's drop session stops updating and the release is lost (#265), so while a drag lasts the tab
    /// shows a static SwiftUI cover in place of the web view: the page's snapshot once it arrives (the web view stays
    /// until then, at most `dragSnapshotWait`, so nothing flashes), else a plain surface. The view leaves the hierarchy as
    /// on a tab switch: the page, its history and its inspector stay (this object keeps them).
    func coverForTabDrag(_ covered: Bool) {
        dragCoverGeneration &+= 1
        guard covered else {
            if dragCover != .none { dragCover = .none }
            return
        }
        dragCover = BrowserDragCover.begin(showsPage: url != nil && failure == nil)
        guard dragCover == .pending else { return }
        let generation = dragCoverGeneration
        let webView = webView
        let wait = dragSnapshotWait
        Task { [weak self] in
            let image = try? await webView.takeSnapshot(configuration: nil)
            self?.dragCoverArrived(image, generation: generation)
        }
        Task { [weak self] in
            guard (try? await Task.sleep(for: wait)) != nil else { return }
            self?.dragCoverArrived(nil, generation: generation)
        }
    }

    private func dragCoverArrived(_ image: NSImage?, generation: Int) {
        guard generation == dragCoverGeneration else { return }
        let next = dragCover.arriving(image)
        if next != dragCover { dragCover = next }
    }

    /// Whether the page is on screen: its container is in a window (a tab not shown has left the hierarchy).
    var isInWindow: Bool { container.window != nil }

    /// The person's navigation (address field, a recent page): reported once it commits (or fails).
    func open(_ target: URL) { load(URLRequest(url: target)) }

    /// Reload; after a failure, the failed URL again (Try Again).
    func reload() {
        if let failure, let target = URL(string: failure.url) {
            open(target)
        } else {
            webView.reload()
        }
    }

    func stop() { webView.stopLoading() }
    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func focusAddress() { addressFocusRequests += 1 }

    func copyURL() {
        guard let current = webView.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(original(current).absoluteString, forType: .string)
    }

    /// Hands the system the URL WebKit is on: for a remote tab's forwarded page that is `http://localhost:<local port>/…`,
    /// reachable while this page holds its lease (until `close()`).
    func openInDefaultBrowser() {
        guard let current = webView.url, BrowserURL.isWeb(current.absoluteString) else { return }
        openExternally(current)
    }

    /// Opens WebKit's inspector for this page, or closes it when open. No public API does (`isInspectable` lets Safari's
    /// Develop menu and the page's Inspect Element attach); WebKit's `_inspector.show`/`close` do, guarded so a WebKit
    /// without them only beeps. It opens docked or in its own window, as the person last left it (WebKit remembers).
    func toggleInspector() {
        let show = !isInspectorShown
        let selector = NSSelectorFromString(show ? "show" : "close")
        guard let inspector = inspector, inspector.responds(to: selector) else {
            NSSound.beep()
            return
        }
        inspector.perform(selector)
        // Set, never toggled: `close` calls `willCloseLocalInspector` synchronously, so a toggle undid its update.
        isInspectorShown = show
    }

    /// Closes the page's inspector, if open: a page whose tab is gone must not leave its inspector window behind.
    func closeInspector() {
        guard isInspectorShown, let inspector = inspector, inspector.responds(to: NSSelectorFromString("close")) else { return }
        inspector.perform(NSSelectorFromString("close"))
        isInspectorShown = false
    }

    /// WebKit opened (Inspect Element, the menu) or is closing (its own close button) the inspector.
    fileprivate func inspectorChanged(shown: Bool) { isInspectorShown = shown }

    /// WebKit's private `_WKInspector` for this page, if this WebKit has one.
    private var inspector: NSObject? {
        let getter = NSSelectorFromString("_inspector")
        guard webView.responds(to: getter) else { return nil }
        return webView.perform(getter)?.takeUnretainedValue() as? NSObject
    }

    /// Removes what the current site saved in this host's data store (cookies, storage, caches), then reloads.
    func clearSiteData() async {
        guard let host = webView.url?.host() else { return }
        let store = webView.configuration.websiteDataStore
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types)
        await store.removeData(ofTypes: types, for: records.filter { BrowserSiteData.matches(recordName: $0.displayName, host: host) })
        webView.reload()
    }

    /// A link activation to `mailto:`/`tel:`.
    fileprivate func openOutside(_ url: URL) { openExternally(url) }

    fileprivate func didCommit(_ navigation: WKNavigation?) {
        guard let committed = webView.url.map(original)?.absoluteString else { return }
        failure = nil
        favicon = nil
        titles.committed(committed)
        if let tab = daemonTab, let update = sync.committed(committed, daemon: tab) { report(update) }
        visited(committed, nil)
    }

    fileprivate func didFinish(_ navigation: WKNavigation?) {
        Task { await loadFavicon() }
    }

    fileprivate func didFail(_ navigation: WKNavigation?, error: any Error) {
        let nsError = error as NSError
        let failedURL = ((nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? webView.url).map(original)
        let failed = failedURL?.absoluteString ?? ""
        // A forward whose host had nothing at that port closed the socket: WebKit saw a lost connection, the lease knows.
        let refused = failedURL.map { forwarding?.isRefused($0) ?? false } ?? false
        // A forward whose local listener died: this Mac's side failed, never "nothing is listening on <host>".
        let stopped = failedURL.map { forwarding?.isForwardStopped($0) ?? false } ?? false
        guard let failure = BrowserLoadFailure.make(
            url: failed, domain: nsError.domain, code: nsError.code, description: nsError.localizedDescription,
            refused: refused, onHost: hostName(), forwardStopped: stopped
        ) else {
            return
        }
        self.failure = failure
        titles.committed(failed)
        if let tab = daemonTab, let update = sync.failed(failed, daemon: tab) { report(update) }
    }

    private func titleChanged() {
        title = webView.title
        guard let current = webView.url.map(original)?.absoluteString else { return }
        if let tab = daemonTab, let update = sync.titleChanged(webView.title, url: current, daemon: tab) {
            submitTitle(update)
        } else {
            // Nothing to report (the daemon already has this title): an earlier pending title for this URL is stale.
            titles.titleUnchanged(url: current)
        }
        if let title = webView.title, !title.isEmpty { visited(current, title) }
    }

    /// Titles go out at most once per `BrowserTitleCoalescer.interval`, the latest one (commits never wait).
    private func submitTitle(_ update: BrowserUpdateParams) {
        guard let due = titles.submit(update, now: Date()) else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow)))
            guard let self, let update = titles.flush() else { return }
            report(update)
        }
    }

    /// Gives up after `BrowserFavicon.timeoutMilliseconds` (the fetch is aborted), so a hanging server never keeps the
    /// call, and with it this page, alive.
    private static let faviconScript = """
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), \(BrowserFavicon.timeoutMilliseconds));
    const load = async () => {
        const link = document.querySelector('link[rel~="icon"]');
        const href = link ? link.href : new URL('/favicon.ico', location.href).href;
        const response = await fetch(href, { signal: controller.signal });
        if (!response.ok) { return null; }
        const blob = await response.blob();
        if (blob.size > \(BrowserFavicon.maxBytes) || !blob.type.startsWith('image/')) { return null; }
        return await new Promise((resolve) => {
            const reader = new FileReader();
            reader.onload = () => resolve(reader.result);
            reader.onerror = () => resolve(null);
            controller.signal.addEventListener('abort', () => resolve(null));
            reader.readAsDataURL(blob);
        });
    };
    try { return await load(); } catch { return null; } finally { clearTimeout(timer); }
    """

    /// The page's icon, read by the page itself (same origin, through the page's own network path) in an isolated world.
    private func loadFavicon() async {
        let page = webView.url
        let result = (try? await webView.callAsyncJavaScript(Self.faviconScript, contentWorld: .defaultClient)) ?? nil
        guard webView.url == page else { return }
        // Raster types only (ImageIO checks the bytes): never an svg/pdf decoder over page-supplied data.
        guard let data = (result as? String).flatMap(BrowserFavicon.data(fromDataURL:)), BrowserFavicon.isAllowedImage(data) else {
            favicon = nil
            return
        }
        // Built from the source ImageIO just type-checked, never re-sniffed by `NSImage(data:)`.
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            favicon = nil
            return
        }
        favicon = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}

/// Forwards WebKit's callbacks to the page (the page itself is `@Observable`, not an `NSObject`).
@MainActor
final class BrowserPageDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    weak var page: BrowserPage?

    // WebKit's private `WKUIDelegatePrivate` callbacks, the only word of the inspector opening or closing on its own.
    @objc(_webView:didAttachLocalInspector:)
    func webViewDidAttachLocalInspector(_ webView: WKWebView, inspector: NSObject) { page?.inspectorChanged(shown: true) }

    @objc(_webView:willCloseLocalInspector:)
    func webViewWillCloseLocalInspector(_ webView: WKWebView, inspector: NSObject) { page?.inspectorChanged(shown: false) }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { page?.didCommit(navigation) }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { page?.didFinish(navigation) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        page?.didFail(navigation, error: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        page?.didFail(navigation, error: error)
    }

    /// The main frame shows only http(s) and `about:` pages; a link activation to `mailto:`/`tel:` opens the system's app,
    /// every other scheme is cancelled (`BrowserNavigation.decide`).
    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        // A remote tab's main frame going to the host's loopback without a forward (a server redirect, a link): cancelled
        // and loaded again through the forward (history keeps the forwarded entries; commits map them back). Sub-resources
        // and other frames are not touched.
        if navigationAction.targetFrame?.isMainFrame ?? true, let url = navigationAction.request.url,
           case .forward = page?.forwardDecision(for: url) ?? .allow {
            decisionHandler(.cancel)
            page?.loadForwarded(navigationAction.request)
            return
        }
        let decision = BrowserNavigation.decide(
            url: navigationAction.request.url?.absoluteString ?? "", isMainFrame: navigationAction.targetFrame?.isMainFrame ?? true,
            isLinkActivated: navigationAction.navigationType == .linkActivated
        )
        decisionHandler(apply(decision, to: navigationAction) ? .allow : .cancel)
    }

    /// `target=_blank` links and `window.open` load in this tab, only for an http(s) page (`BrowserNavigation.popup`).
    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard navigationAction.targetFrame == nil else { return nil }
        let decision = BrowserNavigation.popup(
            url: navigationAction.request.url?.absoluteString ?? "", isLinkActivated: navigationAction.navigationType == .linkActivated
        )
        guard apply(decision, to: navigationAction) else { return nil }
        if let url = navigationAction.request.url, case .forward = page?.forwardDecision(for: url) ?? .allow {
            page?.loadForwarded(navigationAction.request)
        } else {
            webView.load(navigationAction.request)
        }
        return nil
    }

    /// True when the navigation may load; an external one is handed to the page's opener (never under UI tests).
    private func apply(_ decision: BrowserNavigation.Decision, to navigationAction: WKNavigationAction) -> Bool {
        switch decision {
        case .allow:
            return true
        case .cancel:
            return false
        case .openExternally:
            if let url = navigationAction.request.url { page?.openOutside(url) }
            return false
        }
    }
}

/// What a remote tab's page needs from its forwards: `TabForwarding` (tests inject others).
@MainActor
protocol BrowserForwarding: AnyObject {
    func target(for url: URL) async throws -> URL
    func original(_ url: URL) -> URL
    func classify(_ url: URL) -> RemoteLoopbackRewrite.Navigation
    func isRefused(_ originalURL: URL) -> Bool
    func isForwardStopped(_ originalURL: URL) -> Bool
    func release() async
}

extension TabForwarding: BrowserForwarding {}
