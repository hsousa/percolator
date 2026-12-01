import XCTest

/// The browser tab on iOS (#444) against a fixture daemon: New Tab… > Browser opens a blank tab as the remote viewer
/// (no placeholder) with its toolbar and the ⋯ menu, which closes it. The fixture's daemon has no browser host sending
/// frames, so the page video, touch and keys over it are covered by `BrowserTouchInputTests`, `BrowserTouchKeyboardTests`
/// and a manual check.
final class BrowserTabUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    func testANewBrowserTabShowsTheRemoteViewerAndClosesFromItsMenu() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"]))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10))

        // New Tab… > Browser: a blank tab.
        element(app, "workspace.tabs").tap()
        XCTAssertTrue(element(app, "workspace.tabs.popover").waitForExistence(timeout: 5))
        element(app, "workspace.newTab").tap()
        let kind = element(app, "workspace.newTab.kind.browser")
        XCTAssertTrue(kind.waitForExistence(timeout: 5))
        kind.tap()
        XCTAssertTrue(element(app, "browser-surface").waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(element(app, "workspace.placeholder").exists, "a browser tab is no placeholder on iOS")

        // The toolbar: no history yet, the host's chip, the address field, the keyboard and dev-server buttons.
        let back = element(app, "browser-back")
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        XCTAssertFalse(back.isEnabled, "a new tab has no history")
        for id in ["browser-forward", "browser-reload", "browser-host-chip", "browser-url-field", "browser-keyboard",
                   "browser-servers-button", "browser-menu"] {
            XCTAssertTrue(element(app, id).exists, id)
        }
        // The page area says what it is doing: connecting, ended (no browser host here) or the blank tab's servers.
        let pageStates = ["browser-remote-connecting", "browser-remote-ended", "browser-empty-state"]
        let shown = NSPredicate { _, _ in pageStates.contains { self.element(app, $0).exists } }
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: shown, evaluatedWith: nil)], timeout: 20), .completed,
                       app.debugDescription)

        // ⋯ > Close Tab: the tab leaves the layout.
        element(app, "browser-menu").tap()
        let close = element(app, "browser-menu-close")
        XCTAssertTrue(close.waitForExistence(timeout: 5), app.debugDescription)
        close.tap()
        XCTAssertTrue(element(app, "browser-surface").waitForNonExistence(timeout: 10), app.debugDescription)
    }
}
