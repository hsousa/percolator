import PercolatorClient
import PercolatorProtocol
import XCTest

/// #323: a local tab shown by the daemon's browser host. The page reports what it receives
/// by fetching `/e/<what>` from the fixture server (the surface is another process's layer: only a screenshot shows it).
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
        launchApp()
        XCTAssertTrue(element("session-row-work").waitForExistence(timeout: 20))
        element("session-row-work").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))
        addTab("browser")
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

    /// #325: what is on screen is the page, upright, at its own scale, still after a resize and after Back (a page Chromium
    /// kept): a green square in the top left, red beside it, blue in the bottom right corner, white between.
    func testThePageIsDrawnWhereItIs() async throws {
        let server = try FixtureHTTPServer(html: """
        <!doctype html><title>Corners</title><style>
        html,body{margin:0;background:#fff}div{position:fixed;width:80px;height:80px}
        #a{left:0;top:0;background:#0f0}#b{left:80px;top:0;background:#f00}#c{right:0;bottom:0;background:#00f}
        a{position:fixed;left:0;top:200px;width:200px;height:60px;background:#fff}
        </style><div id="a"></div><div id="b"></div><div id="c"></div><a href="/second">.</a><script>
        if (location.pathname == '/second') document.getElementById('b').style.background = '#ff0';
        const size = () => fetch('/e/size/' + innerWidth + 'x' + innerHeight).catch(() => {});
        addEventListener('resize', size); size();
        </script>
        """)
        try await server.start()
        addTeardownBlock { server.stop() }
        let surface = try await openSurface(server)
        try await waitForColours(surface, "first page", second: "red")
        let first = try await path(server, "/e/size/")
        let corner = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -2, dy: -2))
        corner.click(forDuration: 0.3, thenDragTo: corner.withOffset(CGVector(dx: -160, dy: -100)))
        _ = try await path(server, "/e/size/") { $0 != first }
        try await waitForColours(surface, "resized", second: "red")
        surface.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 100, dy: 230)).click()
        try await waitForColours(surface, "second page", second: "yellow")
        app.descendants(matching: .any)["browser-back"].firstMatch.click()
        try await waitForColours(surface, "back", second: "red")
    }

    /// The colours at the square's centres and just past the first two (a page at another scale misses them).
    private func waitForColours(_ surface: XCUIElement, _ what: String, second: String) async throws {
        let want = ["green", second, "white", "white", "blue"]
        var seen: [String] = []
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            let size = surface.frame.size
            let shot = surface.screenshot()
            let image = try XCTUnwrap(NSBitmapImageRep(data: shot.pngRepresentation))
            let scale = CGFloat(image.pixelsWide) / size.width
            let points = [(40, 40), (120, 40), (175, 40), (40, 95), (size.width - 40, size.height - 40)] as [(CGFloat, CGFloat)]
            seen = points.map { Self.name(image.colorAt(x: Int($0.0 * scale), y: Int($0.1 * scale))) }
            if seen == want { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        XCTFail("\(what): \(seen), not \(want)")
    }

    private static func name(_ color: NSColor?) -> String {
        guard let c = color?.usingColorSpace(.sRGB) else { return "none" }
        let bits = [c.redComponent, c.greenComponent, c.blueComponent].map { $0 > 0.6 }
        return switch bits {
        case [true, true, true]: "white"
        case [true, true, false]: "yellow"
        case [true, false, false]: "red"
        case [false, true, false]: "green"
        case [false, false, true]: "blue"
        default: "other"
        }
    }
}
