import XCTest

/// #1280: each workspace surface holding a lease stays live when its session is opened again after another one at
/// compact width. Back there, the pushed detail got a stray `onDisappear` with no `onAppear` after (#1194), and a surface
/// that released its lease then went blank while on screen.
final class LeaseAfterAnotherSessionUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func open(_ app: XCUIApplication, _ session: String) {
        let row = element(app, "session-row-\(session)")
        XCTAssertTrue(row.waitForExistence(timeout: 30), app.debugDescription)
        row.tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10), app.debugDescription)
    }

    /// Back to the sessions list (compact: the pushed detail pops).
    private func back(_ app: XCUIApplication) {
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(element(app, "sessions.list").waitForExistence(timeout: 10), app.debugDescription)
    }

    /// `home` again after `other`: the case #1194's stray disappear hit.
    private func reopen(_ app: XCUIApplication, _ home: String, after other: String) {
        back(app)
        open(app, other)
        back(app)
        open(app, home)
    }

    /// Shows, and is still there once the push settled (the stray disappear lands right after the appear).
    private func assertStaysLive(_ app: XCUIApplication, _ shown: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(shown.waitForExistence(timeout: 20), app.debugDescription, file: file, line: line)
        XCTAssertFalse(shown.waitForNonExistence(timeout: 3), "went blank on screen: \(app.debugDescription)", file: file, line: line)
    }

    private func newTab(_ app: XCUIApplication, _ kind: String) {
        openTabsMenu(app)
        tabsMenuItem(app, "New Tab…").tap()
        let item = element(app, "workspace.newTab.kind.\(kind)")
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
        item.tap()
    }

    func testAPreviewTabStaysLiveOpenedAfterAnotherSession() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"]))
        let app = launchApp(pairedWith: fixture)
        open(app, "demo")
        try await harness.openPreview(fixture, session: fixture.sessions[0].id, path: "README.md")
        openTabsMenu(app)
        let tab = tabsMenuItem(app, "README.md")
        XCTAssertTrue(tab.waitForExistence(timeout: 15), app.debugDescription)
        tab.tap()
        XCTAssertTrue(element(app, "preview-surface").waitForExistence(timeout: 20), app.debugDescription)

        reopen(app, "demo", after: "feature")
        assertStaysLive(app, element(app, "preview-surface"))
    }

    func testADiffTabStaysLiveOpenedAfterAnotherSession() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"], changedFiles: ["README.md"]))
        let app = launchApp(pairedWith: fixture)
        open(app, "demo")
        newTab(app, "diff")
        XCTAssertTrue(element(app, "diff-cards").waitForExistence(timeout: 20), app.debugDescription)

        reopen(app, "demo", after: "feature")
        assertStaysLive(app, element(app, "diff-cards"))
    }

    func testATasksTabStaysLiveOpenedAfterAnotherSession() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"], fakeClaudeTurn: .backgroundTask))
        let app = launchApp(pairedWith: fixture)
        open(app, "demo")
        let chip = element(app, "tasks-chip")
        XCTAssertTrue(chip.waitForExistence(timeout: 30), app.debugDescription)
        chip.tap()
        XCTAssertTrue(element(app, "tasks-list").waitForExistence(timeout: 10), app.debugDescription)

        reopen(app, "demo", after: "feature")
        assertStaysLive(app, element(app, "tasks-list"))
    }

    /// The page area draws only with the media lease: connecting, ended (no browser host here) or the blank tab's servers.
    func testABrowserTabStaysLiveOpenedAfterAnotherSession() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"]))
        let app = launchApp(pairedWith: fixture)
        open(app, "feature")
        newTab(app, "browser")
        XCTAssertTrue(element(app, "browser-surface").waitForExistence(timeout: 15), app.debugDescription)
        let page = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier IN %@", ["browser-remote-connecting", "browser-remote-ended", "browser-empty-state"])).firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 20), app.debugDescription)

        reopen(app, "feature", after: "demo")
        assertStaysLive(app, page)
    }

    func testASimulatorTabStaysLiveOpenedAfterAnotherSession() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"]))
        let app = launchApp(pairedWith: fixture)
        open(app, "feature")
        newTab(app, "simulator")
        XCTAssertTrue(element(app, "simulator-surface").waitForExistence(timeout: 15), app.debugDescription)

        reopen(app, "feature", after: "demo")
        assertStaysLive(app, element(app, "simulator-surface"))
    }
}
