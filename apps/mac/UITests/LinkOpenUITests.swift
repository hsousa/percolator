import PercolatorProtocol
import XCTest

/// Clicked transcript links (#256): a fake `claude` reply links a page of a local fixture server; the link opens in a
/// session browser tab, or (Settings > General `settings-link-open-mode` = System browser) in the system browser, which
/// under UI tests never opens (`AccountLoginFlow.opensInBrowser`), so a plain click then opens no tab and ⌘-click does.
final class LinkOpenUITests: PercolatorUITestCase {
    override var requiresBrowserHost: Bool { true }

    private static let page = "<!doctype html><html><head><title>Link Fixture</title></head><body><p>Linked page</p></body></html>"

    /// Starts the fixture server and writes the fake `claude` whose reply links it as its first words (in place of the
    /// recorded `Hello from Claude.`), so `clickLink`'s coordinate fallback knows where it is. The link has no trailing
    /// slash (`link(to:)`): the page commits `…/`, and its title must still reach the daemon under the tab's URL.
    private func install() async throws -> FixtureHTTPServer {
        let server = try FixtureHTTPServer(html: Self.page)
        try await server.start()
        addTeardownBlock { server.stop() }
        let turn = try String(contentsOf: Self.textTurnFixture, encoding: .utf8)
            .replacingOccurrences(of: "Hello from Claude.", with: "[the fixture page](\(Self.link(to: server))) has the details.")
        try installFakeClaude(turn: turn)
        return server
    }

    /// The fixture page's URL as the reply links it: `server.url` without its trailing slash.
    private static func link(to server: FixtureHTTPServer) -> String {
        server.url.hasSuffix("/") ? String(server.url.dropLast()) : server.url
    }

    /// Seeds, launches, sends `hello`; returns the transcript and the reply.
    private func sendHello(extraArguments: [String] = []) async throws -> (XCUIElement, XCUIElement) {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp(extraArguments: extraArguments)
        selectHomeAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("hello")
        element("composer-send").click()
        let transcript = app.scrollViews["transcript"].firstMatch
        let reply = transcript.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "has the details")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 20), "no reply")
        return (transcript, reply)
    }

    /// Clicks the link run `the fixture page` (⌘ held when `command`): as the link element the accessibility tree exposes
    /// for a `Text` link run when there is one, else at its place in the reply (its first words, on its first line).
    private func clickLink(in transcript: XCUIElement, reply: XCUIElement, command: Bool = false) {
        let title = "the fixture page"
        let link = transcript.links.matching(NSPredicate(format: "label == %@ OR value == %@", title, title)).firstMatch
        // A `Text` link run is exposed as a link element but reported not hittable: click its centre instead.
        let target = link.waitForExistence(timeout: 3)
            ? link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            : reply.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 24, dy: min(reply.frame.height / 2, 9)))
        if command {
            XCUIElement.perform(withKeyModifiers: .command) { target.click() }
        } else {
            target.click()
        }
    }

    private var browserTab: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "tab-browser:")).firstMatch
    }

    func testAClickedLinkOpensInASessionBrowserTab() async throws {
        let server = try await install()
        // The default, whatever an earlier local run left in the Debug app's defaults (the argument domain wins).
        let (transcript, reply) = try await sendHello(extraArguments: ["-linkOpenMode", "sessionBrowser"])

        clickLink(in: transcript, reply: reply)
        XCTAssertTrue(browserTab.waitForExistence(timeout: 10), "no browser tab after clicking the link")
        XCTAssertTrue(browserTab.staticTexts["Link Fixture"].waitForExistence(timeout: 20), "the tab never showed the page title")
        XCTAssertTrue(element("browser-surface").exists, "the new tab isn't shown")

        let stored = try await daemon.poll("the daemon keeps the linked page", timeout: .seconds(10)) {
            // The click lands in the project's home agent (`seed`'s first session is the home, whatever it is named).
            try await self.daemon.sessions().lazy.compactMap { $0.browserTabs?.first }.first
        }
        // The tab opens on the link; once the page commits, the host reports Chromium's canonical URL (empty path as
        // `/`), the same page for `isSamePage`.
        let canonical = Self.link(to: server) + "/"
        XCTAssertTrue([Self.link(to: server), canonical].contains(stored.url), "stored \(stored.url)")
        let titled = try await daemon.poll("the daemon keeps the page title", timeout: .seconds(10)) {
            try await self.daemon.sessions().lazy.compactMap { $0.browserTabs?.first }.first { $0.title == "Link Fixture" }
        }
        XCTAssertEqual(titled.url, canonical)
        // The transcript beside the new tab still shows the reply (with our renderer it once went blank until the tab
        // closed, #552).
        XCTAssertTrue(reply.exists && reply.frame.height > 0 && !reply.frame.intersection(transcript.frame).isNull,
                      "the transcript went blank once the browser tab opened: \(transcript.debugDescription.prefix(1500))")

        // The same page again focuses that tab: still one tab.
        clickLink(in: transcript, reply: reply)
        let tabs = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "tab-browser:"))
        XCTAssertEqual(tabs.count, 1, "clicking the same link opened a second tab")
    }

    func testWithTheSystemBrowserSettingAPlainClickOpensNoTabAndCommandClickDoes() async throws {
        _ = try await install()
        // The setting is changed through the UI below; a local run shares the Debug app's defaults with the next test
        // and with Percolator Dev, so put them back even when an assertion fails.
        addTeardownBlock { UserDefaults(suiteName: "com.butitworks.percolator.debug")?.removeObject(forKey: "linkOpenMode") }
        let (transcript, reply) = try await sendHello()

        openSettings(tab: "General", pane: "settings-link-open-mode")
        element("settings-link-open-mode").click()
        let system = app.menuItems["System browser"]
        XCTAssertTrue(system.waitForExistence(timeout: 5))
        system.click()
        closeSettings(pane: "settings-link-open-mode")

        // The system browser (never opened under UI tests): no tab.
        clickLink(in: transcript, reply: reply)
        let none = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: browserTab)
        XCTAssertEqual(XCTWaiter().wait(for: [none], timeout: 3), .timedOut, "a plain click opened a browser tab under System browser")

        // ⌘ flips it: the session's browser.
        clickLink(in: transcript, reply: reply, command: true)
        XCTAssertTrue(browserTab.waitForExistence(timeout: 10), "⌘-click opened no browser tab")
    }
}
