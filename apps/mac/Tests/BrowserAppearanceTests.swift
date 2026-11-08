import AppKit
import PercolatorClient
import PercolatorProtocol
import Testing
import WebKit
@testable import Percolator_Dev

/// #263: a browser tab's light/dark override.
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserAppearanceTests {
    static let tab = BrowserTabID(host: HostID(rawValue: "h"), local: "b")

    static func page() -> BrowserPage {
        BrowserPage(tabID: tab, dataStore: .nonPersistent(), report: { _ in }, visited: { _, _ in }, openExternally: { _ in })
    }

    @Test func systemInheritsAndLightAndDarkNameTheirAppearance() {
        #expect(BrowserAppearance.allCases == [.system, .light, .dark])
        #expect(BrowserAppearance.system.nsAppearanceName == nil)
        #expect(BrowserAppearance.system.nsAppearance == nil)
        #expect(BrowserAppearance.light.nsAppearance?.name == .aqua)
        #expect(BrowserAppearance.dark.nsAppearance?.name == .darkAqua)
        #expect(BrowserAppearance.allCases.map(\.label) == ["System", "Light", "Dark"])
        #expect(BrowserAppearance.allCases.map(\.accessibilityIdentifier) == [
            "browser-menu-appearance-system", "browser-menu-appearance-light", "browser-menu-appearance-dark",
        ])
    }

    @Test func aPageStartsOnSystemAndSetsItsWebViewsAppearance() {
        let page = Self.page()
        #expect(page.appearance == .system)
        #expect(page.webView.appearance == nil)
        page.setAppearance(.dark)
        #expect(page.appearance == .dark)
        #expect(page.webView.appearance?.name == .darkAqua)
        page.setAppearance(.light)
        #expect(page.webView.appearance?.name == .aqua)
        page.setAppearance(.system)
        #expect(page.appearance == .system)
        #expect(page.webView.appearance == nil, "System inherits the window's appearance again")
    }

    /// The override lives on the page the scene keeps, so a tab switch or region move (a new view over the same page) keeps it.
    @Test func theSceneHandsBackTheSamePageWithItsOverride() {
        let scene = SceneModel()
        let page = scene.browserPage(for: Self.tab) { Self.page() }
        page.setAppearance(.dark)
        let again = scene.browserPage(for: Self.tab) { Self.page() }
        #expect(again === page)
        #expect(again.appearance == .dark)
        #expect(again.webView.appearance?.name == .darkAqua)
        scene.keepBrowserPages([])
    }
}

/// A real `WKWebView` in a window: the web view's `appearance` drives the page's `prefers-color-scheme` (no injected
/// media override needed), live, with the media query's `change` event, both ways against the window's appearance.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct BrowserAppearanceWebKitTests {
    static let html = """
    <!doctype html><title>start</title><script>
    const q = matchMedia('(prefers-color-scheme: dark)');
    const show = () => { document.title = q.matches ? 'Scheme dark' : 'Scheme light'; };
    show(); q.addEventListener('change', show);
    </script>
    """

    private func waitFor(_ what: String, _ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("timed out waiting for \(what)")
    }

    private func prefersDark(_ page: BrowserPage) async throws -> Bool {
        let value = try await page.webView.callAsyncJavaScript(
            "return matchMedia('(prefers-color-scheme: dark)').matches", contentWorld: .page
        )
        return try #require(value as? Bool)
    }

    private func loaded(in windowAppearance: NSAppearance.Name) async throws -> (BrowserPage, NSWindow) {
        let page = BrowserAppearanceTests.page()
        // Never shown: WebKit evaluates the effective appearance of the web view's window even off screen.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: windowAppearance)
        page.container.frame = window.contentView?.bounds ?? .zero
        window.contentView?.addSubview(page.container)
        page.webView.loadHTMLString(Self.html, baseURL: nil)
        try await waitFor("the page's script") { page.title?.hasPrefix("Scheme") == true }
        return (page, window)
    }

    @Test func darkFlipsALightWindowsPageAndSystemFollowsTheWindowAgain() async throws {
        let (page, window) = try await loaded(in: .aqua)
        defer { window.close() }
        #expect(try await prefersDark(page) == false)
        #expect(page.title == "Scheme light")

        page.setAppearance(.dark)
        try await waitFor("the change event (dark)") { page.title == "Scheme dark" }
        #expect(try await prefersDark(page))

        page.setAppearance(.system)
        try await waitFor("the change event (system = light window)") { page.title == "Scheme light" }
        #expect(try await prefersDark(page) == false)
        await page.close()
    }

    @Test func lightFlipsADarkWindowsPageAndSystemFollowsTheWindowAgain() async throws {
        let (page, window) = try await loaded(in: .darkAqua)
        defer { window.close() }
        #expect(try await prefersDark(page))
        #expect(page.title == "Scheme dark")

        page.setAppearance(.light)
        try await waitFor("the change event (light)") { page.title == "Scheme light" }
        #expect(try await prefersDark(page) == false)

        page.setAppearance(.system)
        try await waitFor("the change event (system = dark window)") { page.title == "Scheme dark" }
        #expect(try await prefersDark(page))
        await page.close()
    }
}
