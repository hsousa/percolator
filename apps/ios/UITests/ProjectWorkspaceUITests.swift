import XCTest

/// A project's workspace (#1636, ADR 0067) against a fixture daemon: Overview first and never closed, its tabs shared with
/// the Mac, its chats' state, notifications and Reopen.
final class ProjectWorkspaceUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func wait(_ element: XCUIElement, _ format: String, _ text: String, timeout: TimeInterval = 20) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format, text), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    /// A menu row whose label holds `text` (a revealed tab's row says "New" too).
    private func menuRow(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.collectionViews.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Kept in the result for a look.
    private func keep(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// A tab opened on the Mac shows on the phone, and the other way round; back on the project, its last tab shows.
    func testTabsAreSharedWithTheMacAndOverviewStays() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"]))
        let workspace = try XCTUnwrap(fixture.workspaceID)
        let app = launchApp(pairedWith: fixture)
        let header = element(app, "project-header-demo")
        XCTAssertTrue(header.waitForExistence(timeout: 30), app.debugDescription)
        header.tap()
        XCTAssertTrue(element(app, "project-page").waitForExistence(timeout: 10), app.debugDescription)
        let title = element(app, "workspace.tabs")
        XCTAssertTrue(wait(title, "label CONTAINS %@", "Tabs, Overview"), title.label)
        keep(app, "project-overview")
        openTabsMenu(app)
        XCTAssertFalse(tabsMenuItem(app, "Close Tab").exists, "Overview closes")

        openNewTab(app, "Terminal")
        XCTAssertTrue(element(app, "terminal-surface").waitForExistence(timeout: 10), app.debugDescription)
        let opened = try await harness.openTabKinds(fixture, session: workspace)
        XCTAssertEqual(opened, ["terminal"], "the daemon has the tab, and never Overview")

        try await harness.openPreview(fixture, session: workspace, path: "README.md")
        openTabsMenu(app)
        XCTAssertTrue(menuRow(app, containing: "README.md").waitForExistence(timeout: 10), app.debugDescription)
        tabsMenuItem(app, "Overview").tap()
        XCTAssertTrue(element(app, "project-page").waitForExistence(timeout: 10))
        openTabsMenu(app)
        menuRow(app, containing: "README.md").tap()
        XCTAssertTrue(element(app, "project-page").waitForNonExistence(timeout: 10))

        app.navigationBars.buttons.element(boundBy: 0).tap()
        element(app, "session-row-feature").tap()
        XCTAssertTrue(wait(element(app, "session.detail"), "label == %@", "feature"), app.debugDescription)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        header.tap()
        XCTAssertTrue(wait(title, "label CONTAINS %@", "README.md"), title.label)

        // The split, as in a session: Overview keeps its Settings button in its half.
        openTabsMenu(app)
        tabsMenuItem(app, "Overview").tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let toggle = element(app, "workspace.split.toggle")
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), app.debugDescription)
        toggle.tap()
        XCTAssertTrue(element(app, "workspace.split.right").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element(app, "project-page").exists, app.debugDescription)
        XCTAssertTrue(app.buttons["project-page-settings"].exists, app.debugDescription)
        keep(app, "project-split")
    }

    /// A chat that waits says so on the project's row; its notification opens it; closed, Overview reopens it.
    func testAWaitingChatOpensFromItsNotificationAndReopensOnceClosed() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"], fakeClaudeTurn: .text))
        let workspace = try XCTUnwrap(fixture.workspaceID)
        let app = launchApp(pairedWith: fixture)
        let header = element(app, "project-header-demo")
        XCTAssertTrue(header.waitForExistence(timeout: 30), app.debugDescription)
        try await harness.prompt(fixture, session: workspace, text: FixtureSpec.FakeTurn.approval.prompt)
        XCTAssertTrue(wait(header, "label BEGINSWITH %@", "demo, Waiting for approval", timeout: 30), header.label)
        let rows = app.descendants(matching: .any).matching(identifier: "session-row-demo")
        XCTAssertEqual(rows.count, 1, "the workspace has a row")
        keep(app, "project-row-waiting")
        let group = collapseInANewGroup(app, header)

        let open = element(app, "debug.notification.open")
        XCTAssertTrue(open.waitForExistence(timeout: 30), app.debugDescription)
        open.tap()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10), app.debugDescription)
        let title = element(app, "workspace.tabs")
        XCTAssertFalse(title.label.contains("Overview"), title.label)

        openTabsMenu(app)
        tabsMenuItem(app, "Close Agent").tap()
        // It works on something: closing asks.
        let confirm = app.alerts.buttons.matching(NSPredicate(format: "label != 'Cancel'")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), app.debugDescription)
        confirm.tap()
        XCTAssertTrue(element(app, "project-page").waitForExistence(timeout: 20), "Overview doesn't follow the last tab")
        let reopen = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'project-reopen-chat-'")).firstMatch
        XCTAssertTrue(reopen.waitForExistence(timeout: 10), app.debugDescription)
        keep(app, "project-closed-chat")
        reopen.tap()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 20), app.debugDescription)
        openTabsMenu(app)
        tabsMenuItem(app, "Overview").tap()
        XCTAssertTrue(element(app, "project-page").waitForExistence(timeout: 10))
        XCTAssertFalse(reopen.exists, "a reopened chat stays listed as closed")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(header.waitForExistence(timeout: 10), "the opened project is hidden in its collapsed group")
        XCTAssertEqual(group.value as? String, "expanded")
    }

    /// #1383: the Overview offers setup; it opens the setup chat, and the card is gone while that chat is open.
    func testTheOverviewsSetupCardOpensTheSetupChat() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"], fakeClaudeTurn: .text))
        let app = launchApp(pairedWith: fixture)
        let header = element(app, "project-header-demo")
        XCTAssertTrue(header.waitForExistence(timeout: 30), app.debugDescription)
        header.tap()
        let start = app.buttons["project-setup-start"]
        XCTAssertTrue(start.waitForExistence(timeout: 10), app.debugDescription)
        keep(app, "project-setup-card")
        start.tap()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 20), app.debugDescription)
        let instructions = app.staticTexts.matching(
            NSPredicate(format: "identifier BEGINSWITH 'prompt-bubble-' AND label BEGINSWITH 'Set up this project for Percolator'")).firstMatch
        XCTAssertTrue(instructions.waitForExistence(timeout: 20), app.debugDescription)
        openTabsMenu(app)
        tabsMenuItem(app, "Overview").tap()
        XCTAssertTrue(element(app, "project-page").waitForExistence(timeout: 10))
        XCTAssertFalse(start.exists, "the card stays beside its open chat")
    }

    /// #1731: a setup that failed in a new worktree says so until it works again, and Fix Setup… opens the chat with what broke.
    func testAFailedSetupSaysSoAndOpensTheSetupChat() async throws {
        let fixture = try await startFixture(
            FixtureSpec(project: "demo", sessions: ["main", "fix"], fakeClaudeTurn: .text, failedSetup: "npm ci"))
        let app = launchApp(pairedWith: fixture)
        let header = element(app, "project-header-demo")
        XCTAssertTrue(header.waitForExistence(timeout: 30), app.debugDescription)
        header.tap()
        let detail = app.staticTexts["project-setup-notice-detail"]
        XCTAssertTrue(detail.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(detail.label.hasPrefix("“npm ci” ended with exit code 3 in “fix”."), detail.label)
        XCTAssertFalse(app.buttons["project-setup-notice-dismiss"].exists, "what broke can be dismissed")
        XCTAssertFalse(app.buttons["project-setup-start"].exists, "the first-time card shows too")
        keep(app, "project-setup-broken")
        app.buttons["project-setup-review"].tap()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 20), app.debugDescription)
        let told = app.staticTexts.matching(
            NSPredicate(format: "identifier BEGINSWITH 'prompt-bubble-' AND label CONTAINS 'npm ci'")).firstMatch
        XCTAssertTrue(told.waitForExistence(timeout: 20), app.debugDescription)
    }

    /// A workspace's chat has no Fork from Here (its reply's other actions stay).
    func testAReplyInAWorkspaceOffersNoFork() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"], fakeClaudeTurn: .text))
        let workspace = try XCTUnwrap(fixture.workspaceID)
        let app = launchApp(pairedWith: fixture)
        let header = element(app, "project-header-demo")
        XCTAssertTrue(header.waitForExistence(timeout: 30), app.debugDescription)
        try await harness.prompt(fixture, session: workspace, text: FixtureSpec.FakeTurn.text.prompt)
        header.tap()
        XCTAssertTrue(element(app, "project-page").waitForExistence(timeout: 10), app.debugDescription)
        openTabsMenu(app)
        let row = menuRow(app, containing: "Claude")
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
        let reply = app.collectionViews["transcript"].firstMatch.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Hello from Claude.'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 30), app.debugDescription)
        reply.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1)
        let copy = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Copy'")).firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["Fork from Here"].exists, "a workspace's reply can be forked")
    }

    /// Moves the project into a new group and collapses it: its header is gone from the list. Returns the group's header.
    private func collapseInANewGroup(_ app: XCUIApplication, _ header: XCUIElement) -> XCUIElement {
        header.press(forDuration: 1.2)
        let move = app.buttons["project-menu-move-to-group"]
        XCTAssertTrue(move.waitForExistence(timeout: 5), app.debugDescription)
        move.tap()
        let new = app.buttons["New Group…"]
        XCTAssertTrue(new.waitForExistence(timeout: 5), app.debugDescription)
        new.tap()
        let field = app.textFields["group-name-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        field.typeText("Side")
        app.buttons["group-name-create"].tap()
        let group = element(app, "group-header-Side")
        XCTAssertTrue(group.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "the sheet stayed")
        group.tap()
        XCTAssertTrue(header.waitForNonExistence(timeout: 10), "the group didn't collapse")
        return group
    }
}
