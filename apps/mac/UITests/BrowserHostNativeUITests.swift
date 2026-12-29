import PercolatorClient
import PercolatorProtocol
import XCTest

/// #344: the daemon's browser host never shows native UI; the app does. A right click on the page shows the app's menu
/// (the host's page menu = Back, Forward (CEF 156, measured): Back from it goes back, no Print item), and a page's
/// geolocation request shows the app's permission sheet (Return and Escape deny: the page sees error code 1). Geolocation, not the microphone: getUserMedia never reaches the host's handler (CEF 156, measured), and an
/// allowed location would ask macOS: the test only denies. Needs the embedded host
/// (`Contents/Helpers/Percolator Browser Host.app`): skipped otherwise. The page reports through
/// `fetch('/e/…')` (the surface is another process's layer: XCUITest can't read it).
final class BrowserHostNativeUITests: PercolatorUITestCase {
    static let page = """
    <!doctype html><html><head><title>Native Fixture</title><style>
    html,body{margin:0}#ctx{position:fixed;left:0;top:0;width:100%;height:120px;background:#fc9}
    #ask{position:fixed;left:10px;top:140px;width:200px;height:40px}
    </style></head><body><div id="ctx">right click here</div><button id="ask">ask</button><script>
    const report = p => fetch('/e/' + p, {cache: 'no-store'}).catch(() => {});
    addEventListener('pageshow', () => report('shown' + location.pathname));
    document.getElementById('ask').addEventListener('click', () => {
      navigator.geolocation.getCurrentPosition(() => report('granted'), e => report('denied/' + e.code));
    });
    </script></body></html>
    """

    override func setUp() async throws {
        let binary = ProcessInfo.processInfo.environment["PERCOLATORD_BINARY"] ?? ""
        let hostApp = URL(fileURLWithPath: binary).deletingLastPathComponent().appending(path: "Percolator Browser Host.app")
        guard FileManager.default.fileExists(atPath: hostApp.path) else {
            throw XCTSkip("no embedded browser host at \(hostApp.path) (CEF not fetched)")
        }
        try await super.setUp()
    }

    /// Polls the server (never a fixed pause) until `condition` holds on its request paths.
    private func waitFor(_ server: FixtureHTTPServer, _ what: String, timeout: Duration = .seconds(20),
                         _ condition: ([String]) -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition(server.requestPaths) { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("timed out waiting for \(what); saw \(server.requestPaths)")
        throw HarnessError.timedOut(what)
    }

    private func count(_ server: FixtureHTTPServer, _ path: String) -> Int {
        server.requestPaths.filter { $0 == path }.count
    }

    /// Types the page's URL (on `host`) into the address field and waits until the page at `path` reported itself shown
    /// once more.
    private func go(_ server: FixtureHTTPServer, to path: String, host: String = "127.0.0.1") async throws {
        let before = count(server, "/e/shown" + path)
        let field = element("browser-url-field")
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText("http://\(host):\(server.port)\(path)\r")
        try await waitFor(server, "/e/shown\(path)") { $0.filter { $0 == "/e/shown" + path }.count > before }
    }

    /// Opens a host tab on the fixture page in session "work"; returns the surface once the page showed in it.
    private func openSurface(_ server: FixtureHTTPServer) async throws -> XCUIElement {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "work"])
        launchApp()
        XCTAssertTrue(element("session-row-work").waitForExistence(timeout: 20))
        element("session-row-work").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))
        addTab("browser")
        let surface = element("browser-host-surface")
        XCTAssertTrue(surface.waitForExistence(timeout: 20), "a local tab shows the host surface")
        try await go(server, to: "/")
        let live = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "live"), object: surface)
        XCTAssertEqual(XCTWaiter().wait(for: [live], timeout: 30), .completed, "the surface hosts the page's context")
        return surface
    }

    private func server() async throws -> FixtureHTTPServer {
        let server = try FixtureHTTPServer(html: Self.page)
        try await server.start()
        addTeardownBlock { server.stop() }
        return server
    }

    func testARightClickShowsTheAppsMenuAndBackFromItGoesBack() async throws {
        let server = try await server()
        let surface = try await openSurface(server)
        try await go(server, to: "/second")
        let shownFirst = count(server, "/e/shown/")
        surface.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(CGVector(dx: 60, dy: 60)).rightClick()
        // By id: the menu bar has a "Back" of its own (the selection history).
        let back = app.menuItems.matching(identifier: "browser-native-menu-item-0").firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10), "the app shows the page's context menu, its items with their ids")
        XCTAssertEqual(back.title, "Back")
        XCTAssertTrue(back.isEnabled, "the page has a history entry to go back to")
        XCTAssertFalse(app.menuItems["Print…"].exists || app.menuItems["Print..."].exists || app.menuItems["Print"].exists,
                       "no Print in the host's menus")
        back.click()
        try await waitFor(server, "the first page shown again") { $0.filter { $0 == "/e/shown/" }.count > shownFirst }
        XCTAssertFalse(back.exists, "the menu closed")
    }

    /// ⌘R, ⇧⌘R and ⌘F with the page holding the keys: the page doesn't use them, the app's menus do.
    func testReloadAndFindShortcutsWorkFromThePage() async throws {
        let server = try await server()
        let surface = try await openSurface(server)
        surface.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(CGVector(dx: 60, dy: 60)).click()
        for (name, flags) in [("⌘R", XCUIElement.KeyModifierFlags.command), ("⇧⌘R", [.command, .shift])] {
            let shown = count(server, "/e/shown/")
            app.typeKey("r", modifierFlags: flags)
            try await waitFor(server, "a reload by \(name)") { $0.filter { $0 == "/e/shown/" }.count > shown }
        }
        app.typeKey("f", modifierFlags: .command)
        let field = element("browser-find-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10), "⌘F opens the find bar")
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
        XCTAssertEqual(XCTWaiter().wait(for: [focused], timeout: 5), .completed, "its field has the keys")
        app.typeText("click")
        let status = element("browser-find-status")
        let found = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@ OR label == %@", "1 of 1", "1 of 1"), object: status)
        XCTAssertEqual(XCTWaiter().wait(for: [found], timeout: 10), .completed, "the page's match is counted")
        let picture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        picture.lifetime = .keepAlways
        add(picture)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "Escape closes it")
        let shown = count(server, "/e/shown/")
        app.typeKey("r", modifierFlags: .command)
        try await waitFor(server, "a reload after the bar closed") { $0.filter { $0 == "/e/shown/" }.count > shown }
    }

    func testALocationRequestShowsTheAppsSheetAndDenyReachesThePage() async throws {
        let server = try await server()
        let surface = try await openSurface(server)
        let ask = surface.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(CGVector(dx: 60, dy: 160))
        let deny = app.buttons["browser-permission-deny"]

        // Return denies (Deny is the window's default button).
        ask.click()
        XCTAssertTrue(deny.waitForExistence(timeout: 10), "the app shows the page's permission request as a sheet")
        XCTAssertTrue(app.buttons["browser-permission-allow"].exists)
        app.typeKey(.return, modifierFlags: [])
        try await waitFor(server, "/e/denied/1") { $0.contains("/e/denied/1") }
        XCTAssertTrue(deny.waitForNonExistence(timeout: 5), "the sheet is gone")

        // Escape denies too. Chromium keeps the viewer's explicit deny for the origin (no second prompt there): ask from
        // another origin of the same server.
        try await go(server, to: "/", host: "localhost")
        let denials = count(server, "/e/denied/1")
        ask.click()
        XCTAssertTrue(deny.waitForExistence(timeout: 10), "another origin asks again through the sheet")
        app.typeKey(.escape, modifierFlags: [])
        try await waitFor(server, "a second /e/denied/1") { $0.filter { $0 == "/e/denied/1" }.count > denials }
        XCTAssertTrue(deny.waitForNonExistence(timeout: 5), "the sheet is gone")
    }
}
