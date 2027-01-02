import PercolatorProtocol
import XCTest

/// The project's settings (#115), on the project page since #892 (the header selects it; Home's Edit in Settings and
/// the header's Project Settings… open its Settings); no session has settings (#216). The root session is a row of its own.
final class SettingsUITests: PercolatorUITestCase {
    static let config = #"{"terminals":[{"name":"build","command":"make"}]}"#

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

    func testTheProjectsSettingsAreItsTab() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openProjectSettings()
        XCTAssertTrue(element("tab-settings").waitForExistence(timeout: 10), "the settings are no tab")
        XCTAssertFalse(element("project-page-tabs").exists, "the toolbar still has the Overview / Settings picker")
        XCTAssertTrue(element("settings-project-name").waitForExistence(timeout: 10))
        XCTAssertTrue(element("settings-project-edit").exists)
        XCTAssertTrue(element("settings-default-model").exists)
        // Project only: no scope to switch, no session page.
        XCTAssertFalse(element("settings-scope").exists, "Settings still offers a Session/Project scope")
        XCTAssertFalse(element("settings-session-name").exists, "Settings shows a session page")
        XCTAssertFalse(element("toolbar-settings").exists, "the toolbar still has a Settings button")
    }

    func testAWorktreeSessionHasNoSettings() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        selectRow("feature")
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))
        XCTAssertFalse(element("toolbar-settings").exists, "the toolbar has a Settings button")
        element("session-row-feature").rightClick()
        XCTAssertTrue(app.menuItems["Archive"].waitForExistence(timeout: 5), "the row's menu has no Archive")
        XCTAssertFalse(app.menuItems["Session Settings…"].exists, "the row's menu still offers Session Settings…")
        app.typeKey(.escape, modifierFlags: [])
    }

    func testTheRootRowSelectsTheSession() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        selectRow("feature")
        selectRoot()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))
        waitForRootTitle()
        XCTAssertFalse(element("project-page").exists, "selecting the root row showed the project page")
    }

    func testRenamingTheProjectRenamesTheHeaderAndTheTitle() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openProjectSettings()
        let edit = element("settings-project-edit")
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        edit.click()
        let name = element("project-name-field")
        XCTAssertTrue(name.waitForExistence(timeout: 10), "no name field in the editor")
        name.click()
        name.typeKey("a", modifierFlags: .command)
        name.typeText("renamed\r")

        XCTAssertTrue(projectHeader("renamed").waitForExistence(timeout: 10))
        waitUntilGone("project-header-demo")
        waitForWindowTitle("renamed")
        // #893: the project's sessions keep their names.
        let stored = try await daemon.poll("the project renamed", timeout: .seconds(10)) { () -> (String?, String?)? in
            try await self.daemon.withConnection { _, welcome in
                let names = (welcome.snapshot.projects.first { $0.id == seed.project.id }?.name,
                             welcome.snapshot.sessions.first { $0.id == seed.root.id }?.name)
                return names.0 == "renamed" ? names : nil
            }
        }
        XCTAssertEqual(stored.1, "demo")
    }

    /// #1729: a name set by hand says so, goes back to the repo's, and then follows it.
    func testTheNameGoesBackToAutomaticAndFollowsTheRepo() async throws {
        let seed = try await daemon.seed(
            projectName: "demo", sessions: ["main"], committedFiles: ["package.json": #"{"productName": "Goose Alarm"}"#])
        launchApp()
        openProjectSettings()
        expectText("settings-project-source", contains: "Name: Set by you")
        element("settings-project-edit").click()
        let automatic = element("project-name-automatic")
        XCTAssertTrue(automatic.waitForExistence(timeout: 10), "no way back to the automatic name")
        automatic.click()
        expectText("project-name-source", contains: "From productName in package.json")
        waitUntilGone("project-name-automatic")
        XCTAssertTrue(projectHeader("Goose Alarm").waitForExistence(timeout: 10))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "project-editor-source"
        shot.lifetime = .keepAlways
        add(shot)

        try #"{"productName": "Goose Siren"}"#.write(to: seed.repo.appending(path: "package.json"), atomically: true, encoding: .utf8)
        XCTAssertTrue(projectHeader("Goose Siren").waitForExistence(timeout: 30), "the new name wasn't followed")
    }

    func testAnAgentDefaultPickedInSettingsIsKeptByTheDaemon() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openProjectSettings()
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
                welcome.snapshot.projects.first { $0.id == seed.project.id }?.settings?.agentDefaults.effort == "high" ? true : nil
            }
        }
    }

    // MARK: Archive (from the sidebar; asks only when something still runs, #836)

    /// Waits until the daemon reports the session archived.
    private func expectArchived(_ session: Session) async throws {
        _ = try await daemon.poll("\(session.name) archived", timeout: .seconds(10)) {
            try await self.daemon.withConnection { _, welcome in
                welcome.snapshot.sessions.first { $0.id == session.id }?.status == .archived ? true : nil
            }
        }
    }

    /// #893: a root session named after its project (a former home) is an ordinary row: it renames and archives.
    func testARootSessionNamedAfterItsProjectRenamesAndArchivesLikeAnyRow() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRoot()
        waitForRootTitle()
        rootRow().rightClick()
        // By title: a context menu's items carry no accessibility id (they read `menuAction:`).
        XCTAssertTrue(app.menuItems["Rename…"].waitForExistence(timeout: 5), "the row offers no session rename")
        XCTAssertFalse(app.menuItems["Rename Project…"].exists, "the row renames its project")
        XCTAssertTrue(app.menuItems["Archive"].exists, "the row's menu offers no Archive")
        app.typeKey(.escape, modifierFlags: [])
    }

    func testArchivingFromARowsContextMenuArchivesTheSession() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        let row = element("session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.rightClick()
        let item = app.menuItems["Archive"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the row's menu has no Archive")
        // Nothing runs in it: archived at once, no confirmation.
        item.click()
        waitUntilGone("session-row-feature")
        XCTAssertFalse(app.sheets.firstMatch.exists || app.dialogs.firstMatch.exists, "the archive asked first")
        try await expectArchived(seed.sessions[1])
    }

    // MARK: The header's own controls

    func testTheHeadersNewSessionButtonStillOpensNewSession() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        // The `+` shows while the header is hovered or selected (#892: selecting a session row no longer selects it).
        let plus = newSessionButton()
        openNewSession { plus.click() }
    }

    func testTheHeadersContextMenuOpensTheProjectEditor() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRoot()
        waitForRootTitle()
        projectHeader().rightClick()
        let edit = app.menuItems["Edit Project…"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.click()
        XCTAssertTrue(element("project-editor").waitForExistence(timeout: 10), "Edit Project… didn't open the editor")
    }

    func testTheHeadersProjectSettingsItemOpensThePagesSettings() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        selectRow("feature")
        projectHeader().rightClick()
        let item = app.menuItems["Project Settings…"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the header's menu has no Project Settings…")
        item.click()
        XCTAssertTrue(element("settings-surface").waitForExistence(timeout: 10))
        XCTAssertTrue(element("settings-project-name").waitForExistence(timeout: 10))
    }

    // MARK: Trust

    func testTheCommandsSectionReviewsAndRevokesTrust() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"], committedConfig: Self.config)
        launchApp()
        openProjectSettings()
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

/// The project's default provider and account (#231) on a host with a second provider (`extraProviders`: Claude-backed
/// "Codex"), through the one grouped picker.
final class ProjectDefaultProviderUITests: PercolatorUITestCase {
    override func makeDaemon() throws -> TestDaemon { try TestDaemon(extraProviders: ["codex"]) }

    private func waitForValue(of element: XCUIElement, toContain text: String, timeout: TimeInterval = 10) -> Bool {
        let predicate = NSPredicate(format: "value CONTAINS %@ OR title CONTAINS %@", text, text)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    func testPickingCodexSetsTheDefaultThatNewSessionsAndTheBadgeFollow() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "other"])
        let codexID = try await daemon.createAccount("CodexAcct", provider: "codex")
        launchApp()
        XCTAssertTrue(element("session-row-other").waitForExistence(timeout: 20))
        // Claude is the default, so a Claude session carries no badge.
        XCTAssertFalse(element("session-row-other").label.contains("Provider:"))

        openProjectSettings()
        let picker = element("settings-default-account")
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "no default-account picker")
        XCTAssertTrue(waitForValue(of: picker, toContain: "Claude"), "the picker isn't on Claude: \(picker.value ?? "")")
        XCTAssertFalse(element("settings-default-provider").exists, "the separate provider picker is gone")
        picker.click()
        let items = app.menuItems.allElementsBoundByIndex.map(\.title)
        XCTAssertTrue(items.contains("CodexAcct"), "the menu lacks CodexAcct: \(items)")
        XCTAssertEqual(items.filter { $0 == "System" }.count, 2, "one System row per provider: \(items)")
        app.menuItems["CodexAcct"].click()
        XCTAssertTrue(waitForValue(of: picker, toContain: "Codex (CodexAcct)"), "the pick didn't stick: \(picker.value ?? "")")

        // Both halves reached the daemon in one call.
        let stored = try await daemon.poll("the project default", timeout: .seconds(10)) { () -> Project? in
            let (client, welcome) = try await self.daemon.connect()
            await client.close()
            let project = welcome.snapshot.projects.first { $0.id == seed.project.id }
            return project?.defaultProvider == "codex" ? project : nil
        }
        XCTAssertEqual(stored.defaultAccountID, codexID)

        // The badge's "different from the project default" mode now flags the Claude session.
        let badged = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'Provider: Claude'"), object: element("session-row-other"))
        XCTAssertEqual(XCTWaiter().wait(for: [badged], timeout: 10), .completed, "the Claude row isn't badged: \(element("session-row-other").label)")

        // New Session opens on the project's default provider and account.
        openNewSession { self.newSessionButton().click() }
        expectSettings("Codex · CodexAcct", timeout: 10)
    }
}

/// A project whose default provider is gone from the host (#231): the picker keeps showing it, flagged unavailable, and
/// New Session still works (the sheet opens on Claude).
final class RemovedDefaultProviderUITests: PercolatorUITestCase {
    func testThePickerFlagsAMissingDefaultAndNewSessionsStillCreate() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        daemon.kill()
        try setDefaultProvider("gone", of: seed.project)
        try await daemon.start()
        launchApp()
        openProjectSettings()
        let picker = element("settings-default-account")
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "no default picker")
        let shown = NSPredicate(format: "value CONTAINS 'gone'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: shown, object: picker)], timeout: 10), .completed,
                       "the picker doesn't show the missing provider: \(picker.value ?? "")")
        picker.click()
        XCTAssertTrue(app.menuItems.allElementsBoundByIndex.contains { $0.title.contains("gone") && $0.title.contains("unavailable") },
                      "the menu doesn't flag it: \(app.menuItems.allElementsBoundByIndex.map(\.title))")
        app.typeKey(.escape, modifierFlags: [])

        // A session created with no explicit provider runs Claude.
        let created = try await daemon.createSession(in: seed.project, name: "plain")
        XCTAssertEqual(created.agents.first?.resolvedProvider, .claude)
    }
}

/// The System account's sign-in state (#231): the stub `claude` answers `auth status` as signed in, and the daemon reads it.
final class SystemAccountUITests: PercolatorUITestCase {
    override func makeDaemon() throws -> TestDaemon { try TestDaemon(systemStatus: true) }

    func testSettingsAccountsShowsSystemAndWhoItIsSignedInAs() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(element("accounts-pane").waitForExistence(timeout: 10), "no accounts pane")
        // One section per provider when the host has a second available one (a real `codex` on the machine), else one list.
        let sectioned = element("account-row-default-claude")
        let row = sectioned.waitForExistence(timeout: 10) ? sectioned : element("account-row-default")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no System row")
        XCTAssertTrue(row.staticTexts["System"].exists, "the row isn't called System")
        let shown = NSPredicate(format: "label CONTAINS 'Signed in as ui@example.com' OR value CONTAINS 'Signed in as ui@example.com'")
        let caption = row.staticTexts.matching(shown).firstMatch
        XCTAssertTrue(caption.waitForExistence(timeout: 20), "the System row never showed the sign-in state")
    }
}
