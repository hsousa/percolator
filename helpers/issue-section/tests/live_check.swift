// Whether the shipped github.js still finds its places in GitHub's live pages (#1708): each view in a WebKit page of its
// own, signed in to nothing and keeping nothing. Run by scripts/issue-section-check.sh; section_tests.swift has the rest.
// Usage: live_check <helpers/issue-section> <tries> <seconds per try> <view>=<url>...
// Prints `<view>: found`, `<view>: missed: <what>` or `<view>: unreachable: <why>` per view. Missed = every try got the
// whole page and a place was not in it; a page that did not load, or not all of it, is unreachable, never missed.
// Exit 0 when every view got a verdict, 1 when a page hung, 64 usage.
import AppKit
import WebKit

enum Verdict { case found, missed(String), unreachable(String) }

@MainActor final class LivePage: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    static let world = WKContentWorld.world(name: "percolator-section")
    private let view: WKWebView
    private let window: NSWindow
    private let url: URL
    private var status = 0
    private var failure: String?
    private var notLoaded: String?

    init(_ url: URL, script: String) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // What GitHub's own page failed to load: its scripts, and the data it asks for (WebKit's timings have no status).
        let failures = """
        (() => {
          const tell = (what) => webkit.messageHandlers.failed.postMessage(what);
          addEventListener('error', (e) => { if (e.target.tagName === 'SCRIPT') tell('did not load ' + e.target.src); }, true);
          const fetch = window.fetch;
          window.fetch = async (...request) => {
            const url = new URL(request[0] instanceof Request ? request[0].url : request[0], location.href);
            const own = url.origin === location.origin;
            try {
              const response = await fetch(...request);
              if (own && (response.status === 429 || response.status >= 500)) tell(`HTTP ${response.status} for ${url.pathname}`);
              return response;
            } catch (error) {
              if (own && error.name !== 'AbortError') tell('no answer for ' + url.pathname);
              throw error;
            }
          };
        })();
        """
        for (source, world) in [(failures, WKContentWorld.page), (script, Self.world)] {
            configuration.userContentController.addUserScript(
                WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
        }
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1400, height: 900), configuration: configuration)
        // GitHub's app never starts in a page that is not visible: on screen, but seen and clicked by nobody.
        window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = view
        // A locked or sleeping screen covers every window; WebKit then hides the page unless told not to look (private).
        let occlusion = Selector(("_setWindowOcclusionDetectionEnabled:"))
        if view.responds(to: occlusion) { view.perform(occlusion, with: nil) }
        window.orderFrontRegardless()
        self.url = url
        super.init()
        view.navigationDelegate = self
        configuration.userContentController.add(self, contentWorld: .page, name: "failed")
    }

    func webView(_: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.isForMainFrame { status = (response.response as? HTTPURLResponse)?.statusCode ?? 0 }
        return .allow
    }
    func webView(_: WKWebView, didFail _: WKNavigation!, withError error: any Error) { failure = error.localizedDescription }
    func webView(_: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError error: any Error) { failure = error.localizedDescription }
    func webViewWebContentProcessDidTerminate(_: WKWebView) { failure = "the page's process ended" }

    func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) { notLoaded = notLoaded ?? message.body as? String }

    private func run(_ body: String) async -> String? {
        try? await view.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: Self.world) as? String
    }

    /// Polls `missing` (what is not there yet, "" = all there) until it is empty or the time is up.
    private func wait(_ missing: String, until end: ContinuousClock.Instant) async -> String {
        var last = "the page never answered"
        while failure == nil, status == 0 || status == 200 {
            if let got = await run(missing) { last = got }
            if last.isEmpty || ContinuousClock.now >= end { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return last
    }

    func check(for seconds: Double) async -> Verdict {
        defer { window.close() }
        view.load(URLRequest(url: url))
        let sidebar = await wait("""
            const site = percolatorSites.github;
            if (!site.issue()) return 'the address names no issue';
            if (!site.ready()) return 'the page never says it is ready';
            return site.section() ? '' : 'no place in the sidebar';
            """, until: .now + .seconds(seconds))
        guard sidebar.isEmpty else { return await judge(sidebar) }
        // Narrow: the sidebar goes below the text and the header's icon is what shows (ADR 0074).
        window.setContentSize(NSSize(width: 700, height: 900))
        let icons = await wait("return percolatorSites.github.icons().length ? '' : 'no place in the header of a narrow page';",
                               until: .now + .seconds(seconds))
        return icons.isEmpty ? .found : await judge(icons)
    }

    private func judge(_ missing: String) async -> Verdict {
        if let why = await incomplete() { .unreachable(why) } else { .missed(missing) }
    }

    /// Why a place not found says nothing about GitHub's layout; nil when all of the page came.
    private func incomplete() async -> String? {
        if let failure { return failure }
        guard status == 200 else { return status == 0 ? "no answer" : "HTTP \(status)" }
        guard view.url?.path == url.path else { return "sent to \(view.url?.path ?? "nowhere")" }
        if await run("return document.visibilityState") == "hidden" { return "the page is hidden: no screen to show it on" }
        guard let state = await run("return document.readyState") else { return "the page never answered" }
        return notLoaded ?? (state == "complete" ? nil : "still loading")
    }
}

@MainActor func verdict(_ url: URL, script: String, tries: Int, seconds: Double) async -> Verdict {
    var missed: Verdict?
    var unreachable: Verdict?
    for attempt in 1...tries {
        if attempt > 1 { try? await Task.sleep(for: .seconds(seconds / 4)) }
        switch await LivePage(url, script: script).check(for: seconds) {
        case .found: return .found
        case .missed(let what): missed = .missed(what)
        case .unreachable(let why): unreachable = .unreachable(why)
        }
    }
    return unreachable ?? missed ?? .unreachable("not tried")
}

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
let views = arguments.dropFirst(4).compactMap { argument -> (String, URL)? in
    guard let split = argument.firstIndex(of: "="), let url = URL(string: String(argument[argument.index(after: split)...])) else { return nil }
    return (String(argument[..<split]), url)
}
guard arguments.count > 4, views.count == arguments.count - 4, let tries = Int(arguments[2]), tries > 0, let seconds = Double(arguments[3]),
      let script = try? String(contentsOf: URL(filePath: arguments[1]).appending(path: "github.js"), encoding: .utf8) else {
    print("usage: live_check <helpers/issue-section> <tries> <seconds per try> <view>=<url>...")
    exit(64)
}
Task { @MainActor in
    for (name, url) in views {
        switch await verdict(url, script: script, tries: tries, seconds: seconds) {
        case .found: print("\(name): found")
        case .missed(let what): print("\(name): missed: \(what)")
        case .unreachable(let why): print("\(name): unreachable: \(why)")
        }
    }
    exit(0)
}
// A page that never answers a script would hold the run for ever: past what every try of every view can take.
DispatchQueue.main.asyncAfter(deadline: .now() + 60 + Double(views.count * tries) * seconds * 3) { print("timed out"); exit(1) }
NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
