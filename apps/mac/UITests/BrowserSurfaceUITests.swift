import PercolatorClient
import PercolatorProtocol
import XCTest

/// #323: a local tab shown by the daemon's browser host (`-browserHostView YES`). The page reports what it receives
/// by fetching `/e/<what>` from the fixture server (the surface is another process's layer: XCUITest can't read it).
/// Needs the embedded host (`Contents/Helpers/Percolator Browser Host.app`, absent when CEF couldn't be fetched): skipped
/// otherwise. Clicks at offsets inside the one opaque surface element (its content isn't in the AX tree).
final class BrowserSurfaceUITests: PercolatorUITestCase {
    static let page = """
    <!doctype html><html><head><title>Surface Fixture</title><style>
    html,body{margin:0}#hit{position:fixed;left:0;top:0;width:100%;height:120px;background:#9cf}
    #field{position:fixed;left:10px;top:140px;width:300px;height:30px;font-size:20px}#tall{height:5000px}
    </style></head><body><div id="hit"></div><input id="field"><div id="tall"></div><script>
    const report = p => fetch('/e/' + p).catch(() => {});
    document.getElementById('hit').addEventListener('mousedown', e => { if (e.isTrusted) report('click'); });
    document.getElementById('field').addEventListener('input', e => report('text/' + encodeURIComponent(e.target.value)));
    let pending;
    addEventListener('scroll', () => { clearTimeout(pending); pending = setTimeout(() => report('scroll/' + Math.round(scrollY)), 100); });
    const size = () => report('size/' + innerWidth + 'x' + innerHeight);
    addEventListener('resize', size);
    size();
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

    /// Polls the server (never a fixed pause) for a request whose path starts with `prefix` and passes `matching`.
    private func path(_ server: FixtureHTTPServer, _ prefix: String, timeout: Duration = .seconds(20),
                      matching: (String) -> Bool = { _ in true }) async throws -> String {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let found = server.requestPaths.last(where: { $0.hasPrefix(prefix) && matching($0) }) { return found }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("no \(prefix) request; saw \(server.requestPaths)")
        throw HarnessError.timedOut(prefix)
    }

    /// Opens a host tab on the fixture page in session "work"; returns the surface once it hosts a context.
    private func openSurface(_ server: FixtureHTTPServer) async throws -> XCUIElement {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "work"])
        launchApp(extraArguments: ["-browserHostView", "YES"])
        XCTAssertTrue(element("session-row-work").waitForExistence(timeout: 20))
        element("session-row-work").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))
        element("toolbar-add").click()
        XCTAssertTrue(element("add-browser").waitForExistence(timeout: 5), "the Add menu didn't open")
        element("add-browser").click()
        let surface = element("browser-host-surface")
        XCTAssertTrue(surface.waitForExistence(timeout: 20), "a local tab shows the host surface")
        let field = element("browser-url-field")
        field.click()
        field.typeText(server.url + "\r")
        let live = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "live"), object: surface)
        XCTAssertEqual(XCTWaiter().wait(for: [live], timeout: 30), .completed, "the surface hosts the page's context")
        _ = try await path(server, "/e/size/")
        return surface
    }

    func testAClickTypingAndScrollingReachThePage() async throws {
        let server = try FixtureHTTPServer(html: Self.page)
        try await server.start()
        addTeardownBlock { server.stop() }
        let surface = try await openSurface(server)
        let origin = surface.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        origin.withOffset(CGVector(dx: 60, dy: 60)).click()
        _ = try await path(server, "/e/click")
        origin.withOffset(CGVector(dx: 60, dy: 155)).click()
        app.typeText("hello")
        _ = try await path(server, "/e/text/hello")
        surface.scroll(byDeltaX: 0, deltaY: 400)
        surface.scroll(byDeltaX: 0, deltaY: -400)
        _ = try await path(server, "/e/scroll/") { Int($0.dropFirst("/e/scroll/".count)) ?? 0 > 0 }
    }

    func testTheTabFollowsThePanesSizeAndScreenPlace() async throws {
        let server = try FixtureHTTPServer(html: Self.page)
        try await server.start()
        addTeardownBlock { server.stop() }
        let surface = try await openSurface(server)
        let first = try await path(server, "/e/size/")
        let viewport = try await daemon.poll("the daemon keeps the pane's viewport", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.name == "work" }?.browserTabs?.first?.viewport
        }
        XCTAssertLessThanOrEqual(abs(viewport.w - Int(surface.frame.width)), 2, "tab width = pane width")
        XCTAssertLessThanOrEqual(abs(viewport.h - Int(surface.frame.height)), 2, "tab height = pane height")
        let window = app.windows.firstMatch
        let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -2, dy: -2))
        corner.click(forDuration: 0.3, thenDragTo: corner.withOffset(CGVector(dx: -160, dy: -100)))
        _ = try await path(server, "/e/size/") { $0 != first }
    }
}
