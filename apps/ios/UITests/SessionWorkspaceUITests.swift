import XCTest

/// The session workspace (#435) against a fixture daemon: the title menu (#1262) names the pane shown and lists the daemon
/// layout by area, New Tab… opens a tab where asked (Side by default), the agent tab shows its surface and the others
/// their placeholder, and a tab closes through the daemon. Regular width shows the secondary column. No captions: the
/// transcript runs under the nav bar at both widths.
final class SessionWorkspaceUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Paired with a fixture, the `feature` session opened (a turn in it: its transcript has rows).
    private func openFeature() async throws -> XCUIApplication {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"], fakeClaudeTurn: .text, turnInEverySession: true))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10))
        return app
    }

    /// The transcript starts above the title menu's bottom edge: it runs under the nav bar.
    private func assertTranscriptRunsUnderTheBar(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let transcript = element(app, "transcript")
        XCTAssertTrue(transcript.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
        let title = element(app, "workspace.tabs")
        XCTAssertLessThan(transcript.frame.minY, title.frame.maxY, "the transcript stops under the bar", file: file, line: line)
    }

    func testTheAgentTabShowsItsSurfaceAndIsListedInMain() async throws {
        let app = try await openFeature()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "workspace.placeholder").exists)
        assertTranscriptRunsUnderTheBar(app)

        // The title names the agent's pane; its menu lists it under Main, then the pane commands.
        XCTAssertEqual(element(app, "workspace.tabs").label, "Tabs, Agent")
        openTabsMenu(app)
        XCTAssertTrue(tabsMenuItem(app, "Agent").exists, app.debugDescription)
        XCTAssertTrue(app.collectionViews.staticTexts["Main"].exists, app.debugDescription)
        XCTAssertFalse(app.collectionViews.staticTexts["Side"].exists, "an empty area is listed")
        XCTAssertFalse(tabsMenuItem(app, "Full Screen").isEnabled)
    }

    func testNewTabOpensFilesInSideShowsItAndClosesIt() async throws {
        let app = try await openFeature()
        openTabsMenu(app)
        tabsMenuItem(app, "New Tab…").tap()
        let region = element(app, "workspace.newTab.region")
        XCTAssertTrue(region.waitForExistence(timeout: 5))
        XCTAssertEqual(region.value as? String, "side")
        element(app, "workspace.newTab.kind.files").tap()

        // The daemon's layout now has Files in Side, shown here and named by the title.
        let placeholder = element(app, "workspace.placeholder")
        XCTAssertTrue(placeholder.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForLabel(placeholder, containing: "Files tabs"), placeholder.label)
        XCTAssertTrue(waitForLabel(element(app, "workspace.tabs"), containing: "Files"), element(app, "workspace.tabs").label)
        openTabsMenu(app)
        XCTAssertTrue(app.collectionViews.staticTexts["Side"].exists, app.debugDescription)
        XCTAssertTrue(tabsMenuItem(app, "Files").exists, app.debugDescription)
        // Split With lists the tab it would pair with (disabled: wired by the split issue, #1261).
        XCTAssertTrue(tabsMenuItem(app, "Split With").exists, app.debugDescription)

        // Files can't be opened twice.
        tabsMenuItem(app, "New Tab…").tap()
        XCTAssertTrue(element(app, "workspace.newTab.kind.files").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "workspace.newTab.kind.files").isEnabled)
        element(app, "workspace.newTab.cancel").tap()
        XCTAssertTrue(element(app, "workspace.newTab.kind.files").waitForNonExistence(timeout: 5))

        // Tap a row: the agent's pane shows again.
        openTabsMenu(app)
        tabsMenuItem(app, "Agent").tap()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10))
        XCTAssertTrue(placeholder.waitForNonExistence(timeout: 5))

        // The agent tab can't close (the session's last agent): no Close for it, Move only.
        openTabsMenu(app)
        XCTAssertTrue(tabsMenuItem(app, "Move Tab").exists, app.debugDescription)
        XCTAssertFalse(tabsMenuItem(app, "Close Tab").exists)
        // Show Files, then close it from the menu: it and its emptied area leave the menu.
        tabsMenuItem(app, "Files").tap()
        XCTAssertTrue(placeholder.waitForExistence(timeout: 10))
        openTabsMenu(app)
        tabsMenuItem(app, "Close Tab").tap()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10))
        openTabsMenu(app)
        XCTAssertTrue(tabsMenuItem(app, "Agent").exists)
        XCTAssertFalse(tabsMenuItem(app, "Files").exists)
        XCTAssertFalse(app.collectionViews.staticTexts["Side"].exists)
    }

    /// The live compact <-> regular switch: regular shows Files (side) in the secondary column beside main's Agent, back to
    /// compact still shows Files. The detail's toolbar buttons don't take taps under `debug.sizeClass` on an iPhone (the
    /// forced split overlays the detail): the column toggle is covered by `WorkspacePresentationTests` + a manual check.
    func testRegularWidthShowsTheSecondaryColumn() async throws {
        let app = try await openFeature()
        openTabsMenu(app)
        tabsMenuItem(app, "New Tab…").tap()
        XCTAssertTrue(element(app, "workspace.newTab.kind.files").waitForExistence(timeout: 5))
        element(app, "workspace.newTab.kind.files").tap()
        let placeholder = element(app, "workspace.placeholder")
        XCTAssertTrue(waitForLabel(placeholder, containing: "Files tabs"))

        let toggleSize = app.buttons["debug.sizeClass"]
        toggleSize.tap()
        let secondary = element(app, "workspace.secondary")
        XCTAssertTrue(secondary.waitForExistence(timeout: 10), "no secondary column at regular width")
        XCTAssertTrue(secondary.descendants(matching: .any)["workspace.placeholder"].label.contains("Files tabs"))
        XCTAssertEqual(element(app, "workspace.secondary.toggle").label, "Hide Side Column")
        // No caption over either column: main's transcript runs under the bar, the title names main's pane.
        assertTranscriptRunsUnderTheBar(app)
        XCTAssertEqual(element(app, "workspace.tabs").label, "Tabs, Agent")

        toggleSize.tap()
        XCTAssertTrue(secondary.waitForNonExistence(timeout: 10))
        XCTAssertTrue(waitForLabel(placeholder, containing: "Files tabs"), "compact lost the shown tab")
    }

    private func waitForLabel(_ element: XCUIElement, containing text: String) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: 10) == .completed
    }
}
