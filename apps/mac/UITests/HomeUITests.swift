import PercolatorProtocol
import XCTest

/// The project's Home tab (#216): a fresh home shows it first, pinned (never closed or moved); it lists the project's
/// details and archived sessions, and Restore puts an archived session back in the sidebar.
final class HomeUITests: PercolatorUITestCase {
    func testAFreshHomeShowsItsHomeTabWithTheProjectsDetails() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHome()
        XCTAssertTrue(element("home-surface").waitForExistence(timeout: 10))
        waitForHomeTitle()
        XCTAssertTrue(element("tab-home").exists, "the Home tab isn't in the strip")
        // Home is the strip's first tab: no other tab starts left of it.
        let home = element("tab-home").frame
        let tabs = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'tab-' AND identifier != 'tab-home'"))
        XCTAssertGreaterThan(tabs.count, 0, "the home has no other tab")
        for tab in tabs.allElementsBoundByIndex {
            XCTAssertGreaterThanOrEqual(tab.frame.minX, home.minX, "\(tab.identifier) comes before the Home tab")
        }
        XCTAssertTrue(element("home-details").waitForExistence(timeout: 10))
        let path = element("home-detail-path")
        XCTAssertTrue(path.waitForExistence(timeout: 10))
        let shown = path.value as? String ?? path.label
        XCTAssertTrue(shown.hasSuffix("repos/demo"), "the path reads \(shown), not \(seed.repo.path)")
        XCTAssertFalse(element("home-detail-branch").exists, "a root home lists a branch")

        // Edit in Settings opens the project page's Settings (#892).
        element("home-edit-settings").click()
        XCTAssertTrue(element("settings-surface").waitForExistence(timeout: 10))
        XCTAssertTrue(element("settings-project-name").waitForExistence(timeout: 10))
    }

    /// The Home tab is pinned: no close button, no Close Tab in its menu, and it stays first.
    func testTheHomeTabHasNoCloseAffordance() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHome()
        XCTAssertTrue(element("tab-home").waitForExistence(timeout: 10))
        XCTAssertFalse(element("tab-close-home").exists, "the Home tab has a close button")
        element("tab-home").click()
        element("tab-home").staticTexts.firstMatch.rightClick()
        XCTAssertFalse(app.menuItems["Close Tab"].waitForExistence(timeout: 2), "the Home tab's menu offers Close Tab")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element("home-surface").exists)
    }

    /// Selecting the home's row is like selecting any row: the home comes back on the tab it showed last, not Home. The
    /// header menu's Open Home is what goes to Home.
    func testTheHeaderReturnsToTheHomesLastTabAndOpenHomeGoesHome() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        selectHomeAgent()
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))

        let row = element("session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        waitForWindowTitle("feature")

        selectHome()
        waitForHomeTitle()
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10), "the home didn't come back on its agent tab")
        XCTAssertFalse(element("home-surface").exists, "selecting the home's row forced the Home tab")

        projectHeader().rightClick()
        let openHome = element("project-home-demo")
        XCTAssertTrue(openHome.waitForExistence(timeout: 5))
        openHome.click()
        XCTAssertTrue(element("home-surface").waitForExistence(timeout: 10))
        waitForHomeTitle()
    }

    func testTheHistoryIsEmptyWithNothingArchived() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        selectHome()
        XCTAssertTrue(element("home-surface").waitForExistence(timeout: 10))
        XCTAssertTrue(element("home-history-empty").waitForExistence(timeout: 10))
        XCTAssertFalse(element("home-history").exists)
    }

    func testRestoreReturnsTheSessionToTheSidebarAndSelectsIt() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        let feature = seed.sessions[1]
        try await daemon.archive(feature)
        launchApp()
        selectHome()
        XCTAssertTrue(element("home-history-row-\(feature.id.description)").waitForExistence(timeout: 10))
        XCTAssertFalse(element("session-row-feature").exists)

        let restore = element("home-restore-\(feature.id.description)")
        XCTAssertTrue(restore.waitForExistence(timeout: 10))
        restore.click()

        XCTAssertTrue(element("session-row-feature").waitForExistence(timeout: 10), "the restored session isn't in the sidebar")
        waitForWindowTitle("feature")
        let live = try await daemon.poll("feature restored", timeout: .seconds(10)) { () -> Session? in
            try await self.daemon.sessions().first { $0.id == feature.id && $0.status != .archived }
        }
        XCTAssertEqual(live.id, feature.id)

        // Back on the home, the history no longer lists it.
        selectHome()
        XCTAssertTrue(element("home-history-empty").waitForExistence(timeout: 10))
        XCTAssertFalse(element("home-history-row-\(feature.id.description)").exists)
    }

    /// A session whose worktree can't be checked out again (its branch held elsewhere, #749) can't be restored: the
    /// refusal shows inline, the session stays archived (in the history, not the sidebar).
    func testRestoringASessionWhoseWorktreeCantComeBackShowsTheErrorInline() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        let feature = seed.sessions[1]
        try await daemon.archive(feature, blockingRestore: seed.repo)
        launchApp()
        selectHome()
        let restore = element("home-restore-\(feature.id.description)")
        XCTAssertTrue(restore.waitForExistence(timeout: 10))
        restore.click()

        let error = element("home-restore-error-\(feature.id.description)")
        XCTAssertTrue(error.waitForExistence(timeout: 10), "the refusal isn't shown on the session's row")
        XCTAssertTrue(element("home-surface").exists, "the window left the Home tab")
        XCTAssertTrue(element("home-history-row-\(feature.id.description)").exists, "the session left the history")
        XCTAssertFalse(element("session-row-feature").exists, "the session was restored to the sidebar")
        let stored = try await daemon.sessions().first { $0.id == feature.id }
        XCTAssertEqual(stored?.status, .archived)
    }

    /// Two archived sessions selected and restored together: both return to the sidebar, the last one restored (the
    /// table's order: newest activity first, then id) is selected.
    func testRestoringSeveralSessionsReturnsThemAllAndSelectsTheLast() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature", "fix"])
        let feature = seed.sessions[1], fix = seed.sessions[2]
        try await daemon.archive(feature)
        try await daemon.archive(fix)
        let archived = try await daemon.sessions().filter { $0.id == feature.id || $0.id == fix.id }
        let last = try XCTUnwrap(archived.sorted { lhs, rhs in
            lhs.lastActivityAt != rhs.lastActivityAt ? lhs.lastActivityAt > rhs.lastActivityAt : lhs.id.description < rhs.id.description
        }.last)
        launchApp()
        selectHome()
        let featureRow = element("home-history-row-\(feature.id.description)")
        let fixRow = element("home-history-row-\(fix.id.description)")
        XCTAssertTrue(featureRow.waitForExistence(timeout: 10))
        XCTAssertTrue(fixRow.waitForExistence(timeout: 10))

        featureRow.click()
        XCUIElement.perform(withKeyModifiers: .command) { fixRow.click() }
        fixRow.rightClick()
        let restore = contextMenuItem("Restore")
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        restore.click()

        XCTAssertTrue(element("session-row-feature").waitForExistence(timeout: 10), "feature isn't back in the sidebar")
        XCTAssertTrue(element("session-row-fix").waitForExistence(timeout: 10), "fix isn't back in the sidebar")
        waitForWindowTitle(last.name)
        _ = try await daemon.poll("both restored", timeout: .seconds(10)) { () -> Bool? in
            let live = try await self.daemon.sessions().filter { [feature.id, fix.id].contains($0.id) && $0.status != .archived }
            return live.count == 2 ? true : nil
        }
    }

    /// Double-clicking an archived row opens the session (its transcript, from no sidebar row); so does the context menu's
    /// Open.
    func testAnArchivedRowOpensByDoubleClickAndFromTheContextMenu() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        let feature = seed.sessions[1]
        try await daemon.archive(feature)
        launchApp()
        selectHome()
        let row = element("home-history-row-\(feature.id.description)")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.doubleClick()
        expectArchivedSessionShown("feature")

        selectHome()
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        row.rightClick()
        let open = contextMenuItem("Open")
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.click()
        expectArchivedSessionShown("feature")
        // Opening it restored nothing.
        let stored = try await daemon.sessions().first { $0.id == feature.id }
        XCTAssertEqual(stored?.status, .archived)
    }

    /// Moving the sidebar's selection with the keyboard (#892): from one project's home row onto the next project's
    /// header shows that project's page, one more down its home (here on its Home tab, a fresh home's first). Two
    /// projects with only their homes: no session's composer (which takes focus when it appears) gets in the way.
    func testArrowingOntoAHeaderShowsItsPageThenItsHome() async throws {
        _ = try await daemon.seed(projectName: "alpha", sessions: ["main"])
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHome("alpha")
        waitForHomeTitle("alpha")
        XCTAssertTrue(element("home-surface").waitForExistence(timeout: 10))

        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(element("project-page").waitForExistence(timeout: 10), "arrowing onto the header didn't show its page")
        waitForWindowTitle("demo")

        app.typeKey(.downArrow, modifierFlags: [])
        waitForHomeTitle("demo")
        XCTAssertTrue(element("home-surface").waitForExistence(timeout: 10), "arrowing onto the home row didn't show Home")
    }

    /// Each refused restore shows on its own row, all of them at once.
    func testEachRefusedRestoreShowsOnItsOwnRow() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature", "fix"])
        let feature = seed.sessions[1], fix = seed.sessions[2]
        try await daemon.archive(feature, blockingRestore: seed.repo)
        try await daemon.archive(fix, blockingRestore: seed.repo)
        launchApp()
        selectHome()
        for session in [feature, fix] {
            let restore = element("home-restore-\(session.id.description)")
            XCTAssertTrue(restore.waitForExistence(timeout: 10))
            restore.click()
            XCTAssertTrue(
                element("home-restore-error-\(session.id.description)").waitForExistence(timeout: 10),
                "\(session.name)'s refusal isn't on its row"
            )
        }
        XCTAssertTrue(element("home-restore-error-\(feature.id.description)").exists, "the first refusal went away")
        XCTAssertTrue(element("home-restore-error-\(fix.id.description)").exists)
    }

    // MARK: Helpers

    /// An item of the history table's context menu, by title: a Table's selection context menu doesn't carry its
    /// items' accessibility ids (they read `menuAction:`), and the menu sits under the table (`home-history`).
    private func contextMenuItem(_ title: String) -> XCUIElement {
        element("home-history").menuItems[title]
    }

    /// The window shows the archived session (title, its agent's transcript), not Home, and no sidebar lists it.
    private func expectArchivedSessionShown(_ name: String) {
        waitForWindowTitle(name)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10), "the archived session's transcript isn't shown")
        XCTAssertFalse(element("home-surface").exists, "the window still shows Home")
        XCTAssertFalse(element("session-row-\(name)").exists, "the archived session is listed in the sidebar")
    }
}
