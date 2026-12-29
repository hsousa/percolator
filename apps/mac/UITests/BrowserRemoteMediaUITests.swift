import AppKit
import PercolatorProtocol
import XCTest

/// #317: a paired remote host's browser tab is the host page's video (`BrowserRemoteTabView`)
/// with fractional input. The remote is the harness's second daemon (`startRemoteDaemon`, loopback), whose embedded
/// browser host loads the fixture page; the page reports what it receives by fetching `/e/<what>` from the fixture
/// server (`BrowserSurfaceUITests.page`). The video is a display layer XCUITest can't read: the input view
/// `browser-remote-surface` exposes the stream's size as its value ("video <w>x<h>"). Clicks land at the page point
/// mapped into the aspect-fit video rect. Skipped without the embedded host next to `PERCOLATORD_BINARY`. VM lane.
final class BrowserRemoteMediaUITests: PercolatorUITestCase {
    nonisolated private static let hostName = "Studio"
    private var remote: TestDaemon!

    override func setUp() async throws {
        let binary = ProcessInfo.processInfo.environment["PERCOLATORD_BINARY"] ?? ""
        let hostApp = URL(fileURLWithPath: binary).deletingLastPathComponent().appending(path: "Percolator Browser Host.app")
        guard FileManager.default.fileExists(atPath: hostApp.path) else {
            throw XCTSkip("no embedded browser host at \(hostApp.path) (CEF not fetched)")
        }
        try await super.setUp()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        remote = try await startRemoteDaemon()
        // The first name is the project's home (no sidebar row); `remote-main` is the session the test opens.
        _ = try await remote.seed(projectName: "remote", sessions: ["home", "remote-main"])
        // The paste/copy steps use this Mac's pasteboard: put back what it had (a local-lane run).
        let saved = NSPasteboard.general.string(forType: .string)
        addTeardownBlock { @MainActor in
            NSPasteboard.general.clearContents()
            if let saved { NSPasteboard.general.setString(saved, forType: .string) }
        }
    }

    /// Polls the server (never a fixed pause) for a request whose path starts with `prefix` and passes `matching`.
    private func path(_ server: FixtureHTTPServer, _ prefix: String, timeout: Duration = .seconds(30),
                      matching: (String) -> Bool = { _ in true }) async throws -> String {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let found = server.requestPaths.last(where: { $0.hasPrefix(prefix) && matching($0) }) { return found }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("no \(prefix) request; saw \(server.requestPaths)")
        throw HarnessError.timedOut(prefix)
    }

    /// "video 1280x800" → (1280, 800).
    private static func videoSize(_ value: Any?) -> CGSize? {
        guard let text = value as? String, text.hasPrefix("video ") else { return nil }
        let parts = text.dropFirst("video ".count).split(separator: "x").compactMap { Double($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return nil }
        return CGSize(width: parts[0], height: parts[1])
    }

    /// The surface coordinate of page CSS point `css` in a page of `page` CSS size: the video is aspect-fit in the
    /// surface (letterboxed), page fractions map into it.
    private static func coordinate(in surface: XCUIElement, video: CGSize, page: CGSize, css: CGPoint) -> XCUICoordinate {
        let frame = surface.frame
        let scale = min(frame.width / video.width, frame.height / video.height)
        let rect = CGRect(x: (frame.width - video.width * scale) / 2, y: (frame.height - video.height * scale) / 2,
                          width: video.width * scale, height: video.height * scale)
        let x = rect.minX + css.x / page.width * rect.width
        let y = rect.minY + css.y / page.height * rect.height
        return surface.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(CGVector(dx: x, dy: y))
    }

    /// Pairs the remote, opens a browser tab in its `remote-main` session at `server`'s page and waits for its video;
    /// returns the input view (`browser-remote-surface`).
    private func openRemoteTab(on server: FixtureHTTPServer) async throws -> XCUIElement {
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        try await addAndPairRemote(remote, name: Self.hostName)
        XCTAssertTrue(projectHeader("remote").waitForExistence(timeout: 20))
        XCTAssertTrue(element("session-row-remote-main").waitForExistence(timeout: 20))
        element("session-row-remote-main").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))
        addTab("browser")

        // The remote media view, with the shared toolbar and the host chip.
        let surface = element("browser-remote-surface")
        XCTAssertTrue(surface.waitForExistence(timeout: 20), "a remote tab shows the remote media view")
        XCTAssertFalse(element("browser-host-surface").exists, "never the local host surface for a remote tab")
        let chip = element("browser-host-chip")
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "a remote tab shows its host")
        let chipText = (chip.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? chip.label
        XCTAssertEqual(chipText, Self.hostName)
        let field = element("browser-url-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText(server.url + "\r")

        // A frame: the stream named its size, and the overlay is gone.
        let streaming = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH 'video '"), object: surface)
        XCTAssertEqual(XCTWaiter().wait(for: [streaming], timeout: 60), .completed, "the remote page's video never arrived (\(String(describing: surface.value)))")
        XCTAssertTrue(element("browser-remote-connecting").waitForNonExistence(timeout: 20), "the connecting overlay stays over the video")
        return surface
    }

    func testARemoteTabShowsTheHostsPageAndTakesClicksTypingAndTheClipboard() async throws {
        let server = try FixtureHTTPServer(html: BrowserSurfaceUITests.page)
        try await server.start()
        addTeardownBlock { server.stop() }
        let surface = try await openRemoteTab(on: server)
        let field = element("browser-url-field")
        let video = try XCTUnwrap(Self.videoSize(surface.value))
        let reported = try await path(server, "/e/size/")
        let sizes = reported.dropFirst("/e/size/".count).split(separator: "x").compactMap { Double($0) }
        let page = CGSize(width: sizes.first ?? 0, height: sizes.last ?? 0)
        XCTAssertTrue(sizes.count == 2 && page.width > 0 && page.height > 0, "bad page size \(reported)")

        // A click on the page's top band (full width, 120 CSS px) lands there.
        Self.coordinate(in: surface, video: video, page: page, css: CGPoint(x: page.width / 2, y: 60)).click()
        _ = try await path(server, "/e/click")

        // Typing into the field (CSS 10...310 x 140...170).
        Self.coordinate(in: surface, video: video, page: page, css: CGPoint(x: 80, y: 155)).click()
        app.typeText("hello")
        _ = try await path(server, "/e/text/hello")

        // ⌘V pastes THIS Mac's pasteboard text into the page.
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("world", forType: .string)
        app.typeKey("v", modifierFlags: .command)
        _ = try await path(server, "/e/text/helloworld")

        // ⌘A then ⌘C: the page's selection lands on THIS Mac's pasteboard.
        NSPasteboard.general.clearContents()
        app.typeKey("a", modifierFlags: .command)
        app.typeKey("c", modifierFlags: .command)
        let copied = expectation(for: NSPredicate { _, _ in NSPasteboard.general.string(forType: .string) == "helloworld" }, evaluatedWith: nil)
        await fulfillment(of: [copied], timeout: 20)
        XCTAssertTrue(field.exists && surface.exists, "the tab is still shown")
    }

    /// #418: ⋯ > Show Web Inspector on a remote tab docks the host's inspector below the page as its own video (the
    /// remote daemon reports it open); Hide Web Inspector removes it and the daemon closes it.
    func testARemoteTabOpensItsWebInspectorAsVideo() async throws {
        let server = try FixtureHTTPServer(html: BrowserSurfaceUITests.page)
        try await server.start()
        addTeardownBlock { server.stop() }
        let page = try await openRemoteTab(on: server)
        XCTAssertFalse(element("browser-remote-inspector-surface").exists)

        element("browser-menu").click()
        let show = element("browser-menu-inspector")
        XCTAssertTrue(show.waitForExistence(timeout: 5), "the ⋯ menu has no Web Inspector item")
        XCTAssertTrue(show.isEnabled, "Show Web Inspector is disabled for a remote tab")
        show.click()

        let inspector = element("browser-remote-inspector-surface")
        XCTAssertTrue(inspector.waitForExistence(timeout: 20), "the inspector isn't docked")
        XCTAssertTrue(element("browser-inspector-divider").exists)
        let streaming = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH 'video '"), object: inspector)
        XCTAssertEqual(XCTWaiter().wait(for: [streaming], timeout: 60), .completed,
                       "the inspector's video never arrived (\(String(describing: inspector.value)))")
        XCTAssertTrue(page.exists, "the page stays above it")
        _ = try await remote.poll("the remote daemon has the inspector open", timeout: .seconds(10)) {
            try await self.remote.sessions().first { $0.name == "remote-main" }?.browserTabs?.first { $0.inspector != nil }
        }

        element("browser-menu").click()
        let hide = element("browser-menu-inspector")
        XCTAssertTrue(hide.waitForExistence(timeout: 5))
        XCTAssertTrue(hide.title.contains("Hide") || hide.label.contains("Hide"))
        hide.click()
        waitUntilGone("browser-remote-inspector-surface")
        XCTAssertFalse(element("browser-inspector-divider").exists)
        XCTAssertTrue(page.exists)
        _ = try await remote.poll("the remote daemon closed the inspector", timeout: .seconds(10)) {
            try await self.remote.sessions().first { $0.name == "remote-main" }?.browserTabs?.first { $0.inspector == nil }
        }
    }

    /// Runs the fake `claude` installed for `daemon` on the remote too, keeping the remote's listener settings.
    private func shareFakeClaudeWithRemote() throws {
        func config(_ daemon: TestDaemon) throws -> [String: Any] {
            let data = try Data(contentsOf: daemon.home.appending(path: "config.json"))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        var settings = try config(remote)
        settings["claude"] = try config(daemon)["claude"]
        try JSONSerialization.data(withJSONObject: settings).write(to: remote.home.appending(path: "config.json"), options: .atomic)
    }

    /// #1679: the badge over a remote page names the agent driving it there, and a click on the page takes the tab over.
    func testARemoteTabShowsTheAgentDrivingIt() async throws {
        try installWorkingFakeClaude()
        try shareFakeClaudeWithRemote()
        let server = try FixtureHTTPServer(html: BrowserSurfaceUITests.page)
        try await server.start()
        addTeardownBlock { server.stop() }
        let surface = try await openRemoteTab(on: server)
        let session = try await remote.poll("the remote tab", timeout: .seconds(10)) {
            try await self.remote.sessions().first { $0.name == "remote-main" && $0.browserTabs?.isEmpty == false }
        }
        let tab = try XCTUnwrap(session.browserTabs?.first?.id)
        let (client, _) = try await remote.connect()
        try await client.prompt("hello", to: try XCTUnwrap(session.agents.first?.id))
        await client.close()
        let tool = try await ToolConnectionHelper.connect(home: remote.home)
        addTeardownBlock { await tool.close() }

        let badge = element("browser-agent-badge")
        XCTAssertFalse(badge.exists, "the person drives")
        let answer = try await tool.send(.browserReload(BrowserTabTarget(tabID: tab)))
        if case .failure(let error) = answer { XCTFail("browser.reload refused: \(error.message)") }
        XCTAssertTrue(badge.waitForExistence(timeout: 20))
        XCTAssertTrue(badge.label.hasSuffix("is driving this page"), badge.label)
        surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        waitUntilGone("browser-agent-badge")
    }
}
