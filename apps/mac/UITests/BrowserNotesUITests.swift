import PercolatorClient
import PercolatorProtocol
import XCTest

/// #1646: a note picked on a page, written and sent to the session's agent. Needs the embedded browser host, as
/// `BrowserSurfaceUITests`.
final class BrowserNotesUITests: PercolatorUITestCase {
    static let page = """
    <!doctype html><html><head><title>Notes Fixture</title><style>
    html,body{margin:0}button{position:fixed;left:0;top:0;width:100%;height:120px}
    </style></head><body><button id="buy">Buy now</button><script>
    document.getElementById('buy').addEventListener('click', () => fetch('/e/click').catch(() => {}));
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

    func testANoteIsPickedWrittenAndSent() async throws {
        try installRecordedFakeClaude()
        let server = try FixtureHTTPServer(html: Self.page)
        try await server.start()
        addTeardownBlock { server.stop() }
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "work"])
        launchApp()
        XCTAssertTrue(element("session-row-work").waitForExistence(timeout: 20))
        element("session-row-work").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))
        addTab("browser")
        let surface = element("browser-host-surface")
        XCTAssertTrue(surface.waitForExistence(timeout: 20))
        XCTAssertFalse(element("browser-notes-button").isEnabled, "a blank tab has nothing to note")
        element("browser-url-field").click()
        element("browser-url-field").typeText(server.url + "\r")
        let live = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "live"), object: surface)
        XCTAssertEqual(XCTWaiter().wait(for: [live], timeout: 30), .completed)

        element("browser-notes-button").click()
        XCTAssertTrue(element("browser-notes-hint").waitForExistence(timeout: 10))
        XCTAssertTrue(element("browser-notes-message").exists)
        let button = surface.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 60, dy: 60))
        button.hover()
        XCTAssertTrue(element("browser-notes-highlight").waitForExistence(timeout: 20), "the element under the pointer")
        button.click()
        let field = element("browser-note-field")
        XCTAssertTrue(field.waitForExistence(timeout: 20), "the new note's editor")
        app.typeText("Make it bigger\r")
        waitUntilGone("browser-note-field")
        let chip = element("browser-note-chip-1")
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        XCTAssertTrue(chip.label.contains("Make it bigger") && chip.label.contains("Buy now"), chip.label)
        XCTAssertTrue(element("browser-note-pin-1").waitForExistence(timeout: 10))

        // Closing the tab would lose the note: it asks.
        element("browser-menu").click()
        menuEntry("browser-menu-close").click()
        let cancel = app.sheets.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "no question before closing")
        cancel.click()

        chip.click()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        app.typeText(", please\r")
        waitUntilGone("browser-note-field")
        element("browser-notes-send").click()
        waitUntilGone("browser-notes-message")
        XCTAssertTrue(surface.exists, "the page stays")
        let show = element("browser-notes-show")
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        let sent = try await daemon.poll("the tab's notes are gone", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.name == "work" }?.browserTabs?.first { $0.noteCount == nil }
        }
        XCTAssertNil(sent.noteCount)
        XCTAssertFalse(server.requestPaths.contains { $0.hasPrefix("/e/click") }, "notes mode clicked the page")
        show.click()
        XCTAssertTrue(app.scrollViews["transcript"].firstMatch.waitForExistence(timeout: 10))
    }
}
