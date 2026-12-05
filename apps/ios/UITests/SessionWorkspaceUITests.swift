import XCTest

/// The session workspace (#435) against a fixture daemon: the title menu (#1262) names the pane shown and lists the daemon
/// layout by area, New Tab… opens a tab where asked (Side by default), the agent tab shows its surface and the others
/// their placeholder, and a tab closes through the daemon. A local split (#1263) starts from Split With and closes from
/// its right half's menu, leaving the daemon layout as it was. No captions: the transcript runs under the nav bar.
final class SessionWorkspaceUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Paired with a fixture, the `feature` session opened (a turn in it: its transcript has rows).
    private func openFeature() async throws -> XCUIApplication {
        try await openFeatureOfFixture().app
    }

    private func openFeatureOfFixture() async throws -> (app: XCUIApplication, fixture: Fixture) {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"], fakeClaudeTurn: .text, turnInEverySession: true))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10))
        return (app, fixture)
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
        // A portrait iPhone has no room for two panes: no Split With (#1263).
        XCTAssertFalse(tabsMenuItem(app, "Split With").exists, app.debugDescription)

        // Files can't be opened twice.
        tabsMenuItem(app, "New Tab…").tap()
        XCTAssertTrue(element(app, "workspace.newTab.kind.files").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "workspace.newTab.kind.files").isEnabled)
        // ... and says why; a kind that can open says nothing.
        XCTAssertEqual(element(app, "workspace.newTab.kind.files").value as? String, "Open")
        XCTAssertNotEqual(element(app, "workspace.newTab.kind.terminal").value as? String, "Open")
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

    /// #1263: in landscape (room for two panes, below 900 pt: no split by default) Split With ▸ Files pairs it beside the
    /// agent, each half titled in its half of the bar (the right title at the divider); Close Split from the right half's
    /// menu shows the agent alone. The daemon's layout (the Mac's columns) never changes. Drag and fling: manual.
    func testASplitStartsFromSplitWithAndClosesLeavingTheDaemonLayout() async throws {
        let (app, fixture) = try await openFeatureOfFixture()
        let feature = try XCTUnwrap(fixture.sessions.first { $0.name == "feature" })
        openTabsMenu(app)
        tabsMenuItem(app, "New Tab…").tap()
        XCTAssertTrue(element(app, "workspace.newTab.kind.files").waitForExistence(timeout: 5))
        element(app, "workspace.newTab.kind.files").tap()
        let placeholder = element(app, "workspace.placeholder")
        XCTAssertTrue(waitForLabel(placeholder, containing: "Files tabs"))
        openTabsMenu(app)
        tabsMenuItem(app, "Agent").tap()
        XCTAssertTrue(placeholder.waitForNonExistence(timeout: 10))
        let before = try await harness.layoutChrome(fixture, session: feature.id)

        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let right = element(app, "workspace.split.right")
        XCTAssertFalse(right.waitForExistence(timeout: 2), "a split by default below 900 pt")
        openTabsMenu(app)
        tabsMenuItem(app, "Split With").tap()
        XCTAssertTrue(tabsMenuItem(app, "Files").waitForExistence(timeout: 5), app.debugDescription)
        tabsMenuItem(app, "Files").tap()

        XCTAssertTrue(right.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(waitForLabel(right.descendants(matching: .any)["workspace.placeholder"], containing: "Files tabs"))
        XCTAssertTrue(element(app, "agent-surface").exists)
        XCTAssertEqual(element(app, "workspace.tabs").label, "Left Tabs, Agent")
        let rightTitle = element(app, "workspace.tabs.right")
        XCTAssertEqual(rightTitle.label, "Right Tabs, Files")
        // The right half's title starts at the divider.
        let divider = element(app, "workspace.split.divider")
        XCTAssertTrue(divider.exists, app.debugDescription)
        XCTAssertGreaterThanOrEqual(rightTitle.frame.minX, divider.frame.minX, "\(rightTitle.frame) \(divider.frame)")
        XCTAssertLessThan(rightTitle.frame.minX - divider.frame.maxX, 60, "\(rightTitle.frame) \(divider.frame)")
        let split = try await harness.layoutChrome(fixture, session: feature.id)
        XCTAssertEqual(split, before, "the split changed the daemon's layout")

        rightTitle.tap()
        XCTAssertTrue(tabsMenuItem(app, "Close Split").waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(tabsMenuItem(app, "Swap Sides").exists)
        XCTAssertTrue(tabsMenuItem(app, "Show Alone").exists)
        tabsMenuItem(app, "Close Split").tap()
        XCTAssertTrue(right.waitForNonExistence(timeout: 10))
        XCTAssertEqual(element(app, "workspace.tabs").label, "Tabs, Agent")
        let closed = try await harness.layoutChrome(fixture, session: feature.id)
        XCTAssertEqual(closed, before, "closing the split changed the daemon's layout")
    }

    private func waitForLabel(_ element: XCUIElement, containing text: String) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: 10) == .completed
    }
}
