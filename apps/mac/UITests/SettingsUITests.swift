import PercolatorProtocol
import XCTest

/// The project's home (the sidebar's project header, a session of its own) and the Settings tab (#115).
final class SettingsUITests: PercolatorUITestCase {
    static let config = #"{"terminals":[{"name":"build","command":"make"}]}"#

    /// Opens the selected session's Settings tab from the toolbar and waits for it.
    private func showSettingsTab() {
        let button = element("toolbar-settings")
        XCTAssertTrue(button.waitForExistence(timeout: 10), "no toolbar-settings")
        button.click()
        XCTAssertTrue(element("settings-surface").waitForExistence(timeout: 10), "the Settings tab didn't open")
    }

    /// Waits until the element's label or value contains `text` (a plain `Text` shows it as its label, a selectable one
    /// as its value).
    private func expectText(_ id: String, contains text: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let shown = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        let wait = XCTNSPredicateExpectation(predicate: shown, object: element(id))
        XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: timeout), .completed, "\(id) never showed \(text)", file: file, line: line)
    }

    /// Selects the worktree session `name` from its sidebar row.
    private func selectRow(_ name: String) {
        let row = element("session-row-\(name)")
        XCTAssertTrue(row.waitForExistence(timeout: 20), "no row for \(name)")
        row.click()
        waitForWindowTitle(name)
    }

    /// Picks a page of the home's Settings tab (`settings-scope`, a segmented control: radio buttons on macOS).
    private func showPage(_ title: String) {
        let scope = element("settings-scope")
        XCTAssertTrue(scope.waitForExistence(timeout: 10), "no settings-scope")
        let radio = scope.radioButtons[title]
        let segment = radio.waitForExistence(timeout: 2) ? radio : scope.buttons[title]
        XCTAssertTrue(segment.waitForExistence(timeout: 5), "settings-scope has no \(title)")
        segment.click()
    }

    func testTheToolbarOpensTheSettingsTab() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHome()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))
        showSettingsTab()
        XCTAssertTrue(element("tab-settings").waitForExistence(timeout: 10))
        // The home opens on its Project page.
        XCTAssertTrue(element("settings-scope").waitForExistence(timeout: 10))
        XCTAssertTrue(element("settings-project-name").waitForExistence(timeout: 10))
        XCTAssertFalse(element("settings-session-name").exists, "the Project page shows the session's settings")
    }

    func testSwitchingTheHomesScopeShowsTheSessionPage() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHome()
        showSettingsTab()
        XCTAssertTrue(element("settings-project-name").waitForExistence(timeout: 10))

        showPage("Session")
        XCTAssertTrue(element("settings-session-name").waitForExistence(timeout: 10), "Session showed no session page")
        XCTAssertTrue(element("settings-session-account").exists)
        waitUntilGone("settings-project-name")
        XCTAssertFalse(element("settings-tint").exists, "the Session page shows the project's tint")

        showPage("Project")
        XCTAssertTrue(element("settings-project-name").waitForExistence(timeout: 10), "Project showed no project page")
        waitUntilGone("settings-session-name")
    }

    func testProjectSettingsFromTheHeaderSwitchesAnOpenTabToTheProjectPage() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHome()
        showSettingsTab()
        showPage("Session")
        XCTAssertTrue(element("settings-session-name").waitForExistence(timeout: 10))

        let header = homeHeader()
        header.rightClick()
        let item = app.menuItems["Project Settings…"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no Project Settings… item")
        item.click()
        XCTAssertTrue(element("settings-project-name").waitForExistence(timeout: 10), "the open tab stayed on Session")
        waitUntilGone("settings-session-name")
    }

    func testASessionIsRenamedFromItsSettings() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        selectRow("feature")
        showSettingsTab()
        XCTAssertTrue(element("settings-session-name").waitForExistence(timeout: 10))
        element("settings-rename").click()
        let field = element("rename-session-name")
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no rename sheet")
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText("renamed\r")
        expectText("settings-session-name", contains: "renamed")
    }

    func testTheHomeHasNoRenameInItsSettings() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHome()
        showSettingsTab()
        showPage("Session")
        XCTAssertTrue(element("settings-session-name").waitForExistence(timeout: 10))
        XCTAssertFalse(element("settings-rename").exists, "the home offers a rename")
    }

    func testAWorktreeSessionHasOnlyTheSessionPage() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        selectRow("feature")
        showSettingsTab()
        XCTAssertTrue(element("settings-session-name").waitForExistence(timeout: 10))
        XCTAssertTrue(element("settings-archive").exists)
        XCTAssertFalse(element("settings-scope").exists, "a worktree session offers a scope")
        XCTAssertFalse(element("settings-project-name").exists, "a worktree session shows the project's name")
        XCTAssertFalse(element("settings-tint").exists, "a worktree session shows the project's tint")
        XCTAssertFalse(element("settings-default-model").exists, "a worktree session shows the agent defaults")
        XCTAssertFalse(element("settings-open-project").exists, "a worktree session still links to the project's settings")
    }

    func testTheHeaderSelectsTheHome() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        selectRow("feature")
        selectHome()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))
        waitForHomeTitle()
        // The home is the header, never a row of its own.
        XCTAssertFalse(element("session-row-demo").exists)
    }

    func testRenamingTheProjectRenamesTheHeaderAndTheTitle() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHome()
        showSettingsTab()
        let name = element("settings-project-name")
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.click()
        name.typeKey("a", modifierFlags: .command)
        name.typeText("renamed\r")

        XCTAssertTrue(homeHeader("renamed").waitForExistence(timeout: 10))
        waitUntilGone("project-header-demo")
        waitForHomeTitle("renamed")
        // The home is named after the project, so it follows.
        showPage("Session")
        expectText("settings-session-name", contains: "renamed")
        let stored = try await daemon.withConnection { _, welcome in
            (welcome.snapshot.projects.first { $0.id == seed.project.id }?.name,
             welcome.snapshot.sessions.first { $0.id == seed.home.id }?.name)
        }
        XCTAssertEqual(stored.0, "renamed")
        XCTAssertEqual(stored.1, "renamed")
    }

    func testAnAgentDefaultPickedInSettingsIsKeptByTheDaemon() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHome()
        showSettingsTab()
        let effort = element("settings-default-effort")
        XCTAssertTrue(effort.waitForExistence(timeout: 10))
        effort.click()
        let high = app.menuItems["High"]
        XCTAssertTrue(high.waitForExistence(timeout: 5), "the effort picker has no High")
        high.click()
        expectText("settings-default-effort", contains: "High")

        // The daemon keeps the project's default effort.
        _ = try await daemon.poll("the project's default effort", timeout: .seconds(10)) {
            try await self.daemon.withConnection { _, welcome in
                welcome.snapshot.projects.first { $0.id == seed.project.id }?.agentDefaults?.effort == "high" ? true : nil
            }
        }
    }

    func testTheHomeCannotBeArchivedButAWorktreeSessionCan() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        selectHome()
        showSettingsTab()
        // The project's own settings show only in the home, which opens on them; its session page has no Archive.
        XCTAssertTrue(element("settings-project-name").waitForExistence(timeout: 10))
        showPage("Session")
        XCTAssertTrue(element("settings-session-name").waitForExistence(timeout: 10))
        XCTAssertFalse(element("settings-archive").exists, "the home offers Archive")

        selectRow("feature")
        showSettingsTab()
        XCTAssertTrue(element("settings-archive").waitForExistence(timeout: 10), "a worktree session offers no Archive")
        XCTAssertFalse(element("settings-project-name").exists, "a worktree session shows the project's settings")
    }

    // MARK: Archive (the window's confirmation, from the Settings tab or the sidebar)

    /// Clicks Archive in the "Archive this session?" confirmation (a sheet on macOS, else a dialog).
    private func confirmArchive() {
        let sheet = app.sheets.firstMatch
        let container = sheet.waitForExistence(timeout: 5) ? sheet : app.dialogs.firstMatch
        let archive = container.buttons["Archive"]
        XCTAssertTrue(archive.waitForExistence(timeout: 5), "no Archive in the confirmation")
        archive.click()
    }

    /// Waits until the daemon reports the session archived.
    private func expectArchived(_ session: Session) async throws {
        _ = try await daemon.poll("\(session.name) archived", timeout: .seconds(10)) {
            try await self.daemon.withConnection { _, welcome in
                welcome.snapshot.sessions.first { $0.id == session.id }?.status == .archived ? true : nil
            }
        }
    }

    func testArchivingFromSettingsArchivesTheSession() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        selectRow("feature")
        showSettingsTab()
        let archive = element("settings-archive")
        XCTAssertTrue(archive.waitForExistence(timeout: 10))
        archive.click()
        confirmArchive()
        waitUntilGone("session-row-feature")
        try await expectArchived(seed.sessions[1])
    }

    func testArchivingFromARowsContextMenuArchivesTheSession() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        let row = element("session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.rightClick()
        let item = app.menuItems["Archive…"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the row's menu has no Archive…")
        item.click()
        confirmArchive()
        waitUntilGone("session-row-feature")
        try await expectArchived(seed.sessions[1])
    }

    // MARK: The header's own controls, now that it is a selectable row

    func testTheHeadersNewSessionButtonStillOpensTheSheet() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHome()
        waitForHomeTitle()
        let plus = element("new-session-demo")
        XCTAssertTrue(plus.waitForExistence(timeout: 10))
        plus.click()
        XCTAssertTrue(element("new-session-name").waitForExistence(timeout: 5), "the + didn't open the New Session sheet")
    }

    func testTheHeadersContextMenuStillOpensTheTintPopover() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHome()
        waitForHomeTitle()
        homeHeader().rightClick()
        let tint = app.menuItems["Tint…"]
        XCTAssertTrue(tint.waitForExistence(timeout: 5))
        tint.click()
        XCTAssertTrue(element("tint-popover").waitForExistence(timeout: 10), "Tint… didn't open the popover")
    }

    func testTheHeadersProjectSettingsItemOpensTheHomesSettings() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        selectRow("feature")
        homeHeader().rightClick()
        let item = app.menuItems["Project Settings…"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the header's menu has no Project Settings…")
        item.click()
        waitForHomeTitle()
        XCTAssertTrue(element("settings-surface").waitForExistence(timeout: 10))
        XCTAssertTrue(element("settings-project-name").waitForExistence(timeout: 10))
    }

    func testARowsSessionSettingsItemOpensThatSessionsSettings() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        let row = element("session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.rightClick()
        let item = app.menuItems["Session Settings…"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the row's menu has no Session Settings…")
        item.click()
        waitForWindowTitle("feature")
        XCTAssertTrue(element("settings-archive").waitForExistence(timeout: 10))
    }

    // MARK: Trust

    func testTheCommandsSectionReviewsAndRevokesTrust() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"], committedConfig: Self.config)
        launchApp()
        selectHome()
        showSettingsTab()
        expectText("settings-trust-status", contains: "Needs review")
        XCTAssertFalse(element("settings-trust-revoke").exists, "untrusted commands offer Revoke")

        let review = element("settings-trust-review")
        XCTAssertTrue(review.waitForExistence(timeout: 10))
        review.click()
        XCTAssertTrue(element("trust-review").waitForExistence(timeout: 5))
        element("trust-approve").click()
        expectText("settings-trust-status", contains: "Trusted")
        waitUntilGone("settings-trust-review")

        let revoke = element("settings-trust-revoke")
        XCTAssertTrue(revoke.waitForExistence(timeout: 10))
        revoke.click()
        expectText("settings-trust-status", contains: "Needs review")
        XCTAssertTrue(element("settings-trust-review").waitForExistence(timeout: 10))
    }
}
