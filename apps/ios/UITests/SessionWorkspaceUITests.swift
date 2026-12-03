import XCTest

/// The session workspace (#435) against a fixture daemon: the tab button's popover lists the daemon layout by area,
/// New Tab… opens a tab where asked (Side by default), the agent tab shows its surface and the others their
/// placeholder, and a tab closes through the daemon. Regular width shows the secondary column.
final class SessionWorkspaceUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func tab(_ app: XCUIApplication, prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "workspace-tab-\(prefix)")).firstMatch
    }

    /// Paired with a fixture, the `feature` session opened.
    private func openFeature() async throws -> XCUIApplication {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"]))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10))
        return app
    }

    private func openTabs(_ app: XCUIApplication) {
        let button = element(app, "workspace.tabs")
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.tap()
        XCTAssertTrue(element(app, "workspace.tabs.popover").waitForExistence(timeout: 5))
    }

    func testTheAgentTabShowsItsSurfaceAndIsListedInMain() async throws {
        let app = try await openFeature()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "workspace.placeholder").exists)

        openTabs(app)
        XCTAssertTrue(element(app, "workspace.section.main").exists)
        let agent = tab(app, prefix: "agent:")
        XCTAssertTrue(agent.exists, app.debugDescription)
        XCTAssertEqual(agent.value as? String, "selected")
        XCTAssertFalse(element(app, "workspace.section.side").exists, "an empty area is listed")
    }

    func testNewTabOpensFilesInSideShowsItAndClosesIt() async throws {
        let app = try await openFeature()
        openTabs(app)
        element(app, "workspace.newTab").tap()
        let region = element(app, "workspace.newTab.region")
        XCTAssertTrue(region.waitForExistence(timeout: 5))
        XCTAssertEqual(region.value as? String, "side")
        element(app, "workspace.newTab.kind.files").tap()

        // The daemon's layout now has Files in Side, shown here.
        let placeholder = element(app, "workspace.placeholder")
        XCTAssertTrue(placeholder.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForLabel(placeholder, containing: "Files tabs"), placeholder.label)
        openTabs(app)
        XCTAssertTrue(element(app, "workspace.section.side").waitForExistence(timeout: 5))
        let files = element(app, "workspace-tab-files")
        XCTAssertEqual(files.value as? String, "selected")

        // Files can't be opened twice.
        element(app, "workspace.newTab").tap()
        XCTAssertTrue(element(app, "workspace.newTab.kind.files").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "workspace.newTab.kind.files").isEnabled)
        app.navigationBars.buttons.firstMatch.tap()

        // Long-press: close it; the agent tab is shown again.
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        files.press(forDuration: 1)
        let close = app.buttons["Close Tab"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10))
        XCTAssertTrue(placeholder.waitForNonExistence(timeout: 5))
        // The popover stays up after a row action: the row and its emptied area are gone from it.
        XCTAssertTrue(files.waitForNonExistence(timeout: 5))
        XCTAssertFalse(element(app, "workspace.section.side").exists)
    }

    /// The live compact <-> regular switch: regular shows Files (side) in the secondary column beside main's Agent, back to
    /// compact still shows Files. The detail's toolbar buttons don't take taps under `debug.sizeClass` on an iPhone (the
    /// forced split overlays the detail): the column toggle is covered by `WorkspacePresentationTests` + a manual check.
    func testRegularWidthShowsTheSecondaryColumn() async throws {
        let app = try await openFeature()
        openTabs(app)
        element(app, "workspace.newTab").tap()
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

        toggleSize.tap()
        XCTAssertTrue(secondary.waitForNonExistence(timeout: 10))
        XCTAssertTrue(waitForLabel(placeholder, containing: "Files tabs"), "compact lost the shown tab")
    }

    private func waitForLabel(_ element: XCUIElement, containing text: String) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: 10) == .completed
    }
}
