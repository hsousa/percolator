import PercolatorClient
import PercolatorProtocol
import XCTest

/// #1679: the badge over a page an agent drives names it, shows it when clicked, and goes when the person takes over. #1680:
/// its buttons take the page from the agent and hand it back.
/// Needs the embedded browser host, as `BrowserSurfaceUITests`.
final class BrowserAgentBadgeUITests: PercolatorUITestCase {
    override func setUp() async throws {
        let binary = ProcessInfo.processInfo.environment["PERCOLATORD_BINARY"] ?? ""
        let hostApp = URL(fileURLWithPath: binary).deletingLastPathComponent().appending(path: "Percolator Browser Host.app")
        guard FileManager.default.fileExists(atPath: hostApp.path) else {
            throw XCTSkip("no embedded browser host at \(hostApp.path) (CEF not fetched)")
        }
        try await super.setUp()
    }

    func testTheBadgeShowsTheAgentAndAClickOnThePageEndsIt() async throws {
        try installWorkingFakeClaude()
        let server = try FixtureHTTPServer(html: BrowserSurfaceUITests.page)
        try await server.start()
        addTeardownBlock { server.stop() }
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "work"])
        launchApp()
        XCTAssertTrue(element("session-row-work").waitForExistence(timeout: 20))
        element("session-row-work").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))
        let work = try await daemon.poll("the session", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.name == "work" }
        }
        let agent = try XCTUnwrap(work.agents.first?.id)
        let (client, _) = try await daemon.connect()
        try await client.prompt("hello", to: agent)
        await client.close()
        let tool = try await ToolConnectionHelper.connect(home: daemon.home)
        addTeardownBlock { await tool.close() }

        addTab("browser")
        let surface = element("browser-host-surface")
        XCTAssertTrue(surface.waitForExistence(timeout: 20))
        element("browser-url-field").click()
        element("browser-url-field").typeText(server.url + "\r")
        let live = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "live"), object: surface)
        XCTAssertEqual(XCTWaiter().wait(for: [live], timeout: 30), .completed)
        let badge = element("browser-agent-badge")
        XCTAssertFalse(badge.exists, "the person drives")

        let tab = try await daemon.poll("the browser tab", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.id == work.id }?.browserTabs?.first?.id
        }
        // Whatever the person's address left behind is told to the agent once (`browserTaken`), so it may need a second go.
        func drive() async throws {
            for _ in 0..<2 {
                guard case .failure = try await tool.send(.browserReload(BrowserTabTarget(tabID: tab))) else { return }
            }
            XCTFail("the agent can't drive the tab")
        }
        try await drive()
        XCTAssertTrue(badge.waitForExistence(timeout: 10))
        XCTAssertTrue(badge.label.hasSuffix("is driving this page"), badge.label)
        let takeOver = element("browser-take-over"), handBack = element("browser-hand-back")
        let whole = badge.frame.union(takeOver.frame)
        XCTAssertLessThan(abs(whole.midX - surface.frame.midX), 12, "centred at the top")
        XCTAssertLessThan(badge.frame.maxY - surface.frame.minY, 60, "centred at the top")
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.lifetime = .keepAlways
        add(shot)

        // The glow over the edge lets the click through to the page, which is the person taking over.
        surface.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 5, dy: 90)).click()
        waitUntilGone("browser-agent-badge")
        let deadline = ContinuousClock.now + .seconds(10)
        while !server.requestPaths.contains(where: { $0.hasPrefix("/e/click") }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(server.requestPaths.contains { $0.hasPrefix("/e/click") }, "the click at the page's edge never arrived")

        try await drive()
        XCTAssertTrue(takeOver.waitForExistence(timeout: 10))
        takeOver.click()
        XCTAssertTrue(handBack.waitForExistence(timeout: 10))
        // Plain text, not a button: nobody to show.
        XCTAssertEqual(badge.value as? String, "You have this page")
        for _ in 0..<2 {
            guard case .failure(let error) = try await tool.send(.browserReload(BrowserTabTarget(tabID: tab))) else {
                XCTFail("the agent reloaded a held page")
                break
            }
            XCTAssertEqual(error.code, .browserHeld)
        }
        // Working in the page keeps it.
        surface.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 5, dy: 90)).click()
        XCTAssertTrue(handBack.exists)
        let heldShot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        heldShot.lifetime = .keepAlways
        add(heldShot)
        handBack.click()
        waitUntilGone("browser-hand-back")
        XCTAssertFalse(badge.exists, "nobody drives until the agent acts")

        try await drive()
        XCTAssertTrue(badge.waitForExistence(timeout: 10))
        badge.click()
        let agentTab = element("tab-agent:\(agent)")
        XCTAssertTrue(agentTab.waitForExistence(timeout: 10))
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: agentTab)
        XCTAssertEqual(XCTWaiter().wait(for: [selected], timeout: 10), .completed, "the badge didn't show the agent")
        XCTAssertTrue(app.scrollViews["transcript"].firstMatch.waitForExistence(timeout: 10))
    }
}
