import XCTest

/// Stop and Archive a session, Remove a project (#439) against a fixture daemon, as on the Mac: a session the harness
/// sets working (`.approval`, waiting on its Bash approval) offers Stop in its row menu; Archive asks only while work
/// runs, then stops it; Remove Project… asks with the Mac's confirmation, from the header menu or the palette, and asks
/// again (`afterBusy`) when work started while it was up.
final class SessionControlsUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// `demo` with its home (`session-row-demo`) and `asks`, `asks` working on its approval once the app is linked.
    private func launchWorking() async throws -> XCUIApplication {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "asks"], fakeClaudeTurn: .text))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "session-row-asks").waitForExistence(timeout: 30), app.debugDescription)
        let asks = try XCTUnwrap(fixture.sessions.first { $0.name == "asks" })
        try await harness.prompt(fixture, session: asks.id, text: FixtureSpec.FakeTurn.approval.prompt)
        // Notified once the approval waits: the turn is under way.
        let asked = app.descendants(matching: .any).matching(identifier: "debug.notification")
            .matching(NSPredicate(format: "label CONTAINS 'Approval needed'")).firstMatch
        XCTAssertTrue(asked.waitForExistence(timeout: 30), app.debugDescription)
        return app
    }

    /// Long-presses `target` until its menu shows; the item `id`, nil when the menu has none.
    private func menuItem(_ app: XCUIApplication, on target: XCUIElement, _ id: String) -> XCUIElement? {
        target.press(forDuration: 1.2)
        let item = app.buttons[id]
        return item.waitForExistence(timeout: 5) ? item : nil
    }

    /// Stop is offered while an agent works and the daemon takes it (no refusal); an idle session offers none and its
    /// Archive asks nothing. The turn's end is the daemon's (#702, Core tests): the recorded fake `claude` never answers
    /// an interrupt while it waits on its approval. (Menus close only by picking an item: XCUITest can't dismiss one.)
    func testStopIsOfferedWhileWorkingAndAnIdleSessionArchivesUnasked() async throws {
        let app = try await launchWorking()
        let stop = try XCTUnwrap(menuItem(app, on: element(app, "session-row-asks"), "session-menu-stop"), app.debugDescription)
        stop.tap()
        let refused = app.alerts["Couldn’t do that"]
        XCTAssertFalse(refused.waitForExistence(timeout: 3), "the daemon refused Stop: \(app.debugDescription)")

        let idle = element(app, "session-row-demo")
        let archive = try XCTUnwrap(menuItem(app, on: idle, "session-menu-archive"), app.debugDescription)
        XCTAssertFalse(app.buttons["session-menu-stop"].exists, "an idle session offers Stop")
        archive.tap()
        XCTAssertTrue(idle.waitForNonExistence(timeout: 30), "the idle session wasn't archived")
        XCTAssertFalse(app.buttons["archive-confirm"].exists, "an idle session's archive asked")
    }

    /// The daemon refuses `ifIdle` while work runs: the question names the session, nothing archived until its Archive
    /// (`stopWork`). Its Cancel is the system's (an iPhone's dialog draws none).
    func testArchivingWhileWorkRunsAsksThenStopsItAndArchives() async throws {
        let app = try await launchWorking()
        let row = element(app, "session-row-asks")
        let archive = try XCTUnwrap(menuItem(app, on: row, "session-menu-archive"), app.debugDescription)
        archive.tap()

        let confirm = app.buttons["archive-confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["asks is still running something. Archiving stops its agent and terminals."].exists)
        XCTAssertTrue(row.exists, "archived before the answer")
        confirm.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 30), "the confirmed archive left the session listed")
        XCTAssertTrue(element(app, "session-row-demo").exists)
    }

    /// `demo`'s home session with an unfinished child `helper` (#1270) that has uncommitted changes.
    private func launchWithChild() async throws -> XCUIApplication {
        let fixture = try await startFixture(FixtureSpec(
            project: "demo", fakeClaudeTurn: .text, child: .init(name: "helper", changedFiles: ["notes.txt"])))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "session-row-helper").waitForExistence(timeout: 30), app.debugDescription)
        return app
    }

    /// #1270: archiving a parent with an unfinished child asks first (nothing archived meanwhile); Archive Them asks
    /// again, destructively, naming the child's losses; Discard and Archive archives both.
    func testArchivingAParentAsksAboutItsChildThenItsLossesAndArchivesBoth() async throws {
        let app = try await launchWithChild()
        let parent = element(app, "session-row-demo")
        let child = element(app, "session-row-helper")
        let archive = try XCTUnwrap(menuItem(app, on: parent, "session-menu-archive"), app.debugDescription)
        archive.tap()

        let archiveThem = app.buttons["archive-children-archive"].firstMatch
        XCTAssertTrue(archiveThem.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["archive-children-keep"].exists && app.buttons["archive-children-cancel"].exists)
        XCTAssertTrue(app.staticTexts["“demo” has a child session that hasn't finished"].exists, app.debugDescription)
        XCTAssertTrue(parent.exists && child.exists, "archived before the answer")
        archiveThem.tap()

        let discard = app.buttons["archive-child-losses-discard"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 10), app.debugDescription)
        let losses = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'helper: uncommitted changes'")).firstMatch
        XCTAssertTrue(losses.exists, "the losses aren't named: \(app.debugDescription)")
        XCTAssertTrue(parent.exists && child.exists, "archived before the second answer")
        discard.tap()
        XCTAssertTrue(parent.waitForNonExistence(timeout: 30), "the parent is still listed")
        XCTAssertTrue(child.waitForNonExistence(timeout: 30), "the child is still listed")
    }

    /// #1270: Keep Running archives the parent alone; its child stays listed. Cancel first sends nothing.
    func testKeepRunningArchivesTheParentAndLeavesItsChild() async throws {
        let app = try await launchWithChild()
        let parent = element(app, "session-row-demo")
        let child = element(app, "session-row-helper")
        try XCTUnwrap(menuItem(app, on: parent, "session-menu-archive"), app.debugDescription).tap()
        let cancel = app.buttons["archive-children-cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), app.debugDescription)
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        XCTAssertFalse(parent.waitForNonExistence(timeout: 2), "Cancel archived the parent")

        try XCTUnwrap(menuItem(app, on: parent, "session-menu-archive"), app.debugDescription).tap()
        let keep = app.buttons["archive-children-keep"].firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 10), app.debugDescription)
        keep.tap()
        XCTAssertTrue(parent.waitForNonExistence(timeout: 30), "the parent is still listed")
        XCTAssertTrue(child.exists, "the kept child went too")
        XCTAssertFalse(app.buttons["archive-child-losses-discard"].exists, "keeping the child asked about its losses")
    }

    func testRemovingAProjectFromThePaletteAsksAndRemovesIt() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"], group: .init(name: "Work", projects: ["alpha"])))
        let app = launchApp(pairedWith: fixture)
        let demo = element(app, "project-header-demo")
        XCTAssertTrue(demo.waitForExistence(timeout: 30), app.debugDescription)

        element(app, "shell.palette").tap()
        let field = element(app, "palette-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.tap()
        field.typeText("demo")
        let row = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'palette-row-project:' AND label BEGINSWITH 'demo'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.press(forDuration: 1)
        let remove = app.buttons["Remove Project…"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5), app.debugDescription)
        remove.tap()

        // Asked once the palette is gone; nothing runs, so it names no work.
        let confirm = app.buttons["remove-project-confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element(app, "palette").waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Archived history is deleted. The folder stays on disk."].exists, app.debugDescription)
        confirm.tap()
        XCTAssertTrue(demo.waitForNonExistence(timeout: 30), "the project is still listed")
        XCTAssertTrue(element(app, "project-header-alpha").exists, "another project went too")
    }

    func testWorkThatStartsWhileAskingAsksAgainThenRemoves() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "asks"], fakeClaudeTurn: .text))
        let app = launchApp(pairedWith: fixture)
        let demo = element(app, "project-header-demo")
        XCTAssertTrue(element(app, "session-row-asks").waitForExistence(timeout: 30), app.debugDescription)
        let remove = try XCTUnwrap(menuItem(app, on: demo, "project-menu-remove"), app.debugDescription)
        remove.tap()
        let confirm = app.buttons["remove-project-confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), app.debugDescription)

        // Work starts while the question is up: the removal it named (none) is refused and asked again.
        let asks = try XCTUnwrap(fixture.sessions.first { $0.name == "asks" })
        try await harness.prompt(fixture, session: asks.id, text: FixtureSpec.FakeTurn.approval.prompt)
        let asked = app.descendants(matching: .any).matching(identifier: "debug.notification")
            .matching(NSPredicate(format: "label CONTAINS 'Approval needed'")).firstMatch
        XCTAssertTrue(asked.waitForExistence(timeout: 30), app.debugDescription)
        confirm.tap()

        let again = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'will stop.'")).firstMatch
        XCTAssertTrue(again.waitForExistence(timeout: 10), "no second question naming the work: \(app.debugDescription)")
        XCTAssertTrue(demo.exists, "removed without asking again")
        app.buttons["remove-project-confirm"].firstMatch.tap()
        XCTAssertTrue(demo.waitForNonExistence(timeout: 30), "the project is still listed")
    }
}
