import PercolatorProtocol
import XCTest

/// Setting a project up with an agent (#1383): the Overview's card, its chat, and the command that stays after a dismissal.
final class ProjectSetupUITests: PercolatorUITestCase {
    /// Waits for the project's setup chat and its tab.
    private func waitForSetupTab(of project: ProjectID) async throws -> ProjectSetup {
        let setup = try await daemon.poll("the setup chat", timeout: .seconds(20)) {
            try await daemon.projects().first { $0.id == project }?.setup.flatMap { $0.agentID == nil ? nil : $0 }
        }
        let agent = try XCTUnwrap(setup.agentID)
        XCTAssertTrue(element("tab-agent:\(agent.description)").waitForExistence(timeout: 20), "the setup chat has no tab")
        return setup
    }

    func testTheCardOpensTheSetupChatAndHidesWhileItIsOpen() async throws {
        try installRecordedFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openProjectPage()
        let start = element("project-setup-start")
        XCTAssertTrue(start.waitForExistence(timeout: 10), "Overview offers no setup")
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "setup-card"
        shot.lifetime = .keepAlways
        add(shot)
        start.click()
        let setup = try await waitForSetupTab(of: seed.project.id)
        XCTAssertFalse(setup.answered)
        element("tab-\(Surface.overview.id)").click()
        XCTAssertTrue(element("project-page").waitForExistence(timeout: 10))
        waitUntilGone("project-setup-start")
    }

    /// Dismissed by another client: gone here too, and Set Up Project… still opens the chat.
    func testADismissalElsewhereHidesTheCardAndTheCommandStays() async throws {
        try installRecordedFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openProjectPage()
        XCTAssertTrue(element("project-setup-dismiss").waitForExistence(timeout: 10), "Overview offers no setup")
        _ = try await daemon.withConnection { client, _ in
            try await client.request(.projectDismissSetup(ProjectTarget(projectID: seed.project.id)))
        }
        waitUntilGone("project-setup-start")
        projectHeader().rightClick()
        let item = element("project-menu-set-up")
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the project's menu has no Set Up Project…")
        item.click()
        _ = try await waitForSetupTab(of: seed.project.id)
    }

    private func setUserSetting(_ key: ProjectSettingKey, _ value: ProjectSettingValue, of project: ProjectID) async throws {
        let response = try await daemon.withConnection { client, _ in
            try await client.request(.projectUpdateSetting(UpdateProjectSettingParams(projectID: project, key: key, user: .set(value))))
        }
        guard case .project = response else { return XCTFail("\(key.rawValue) isn't saved: \(response)") }
    }

    private func noticeDetail() -> String {
        let detail = element("project-setup-notice-detail")
        return detail.value as? String ?? detail.label
    }

    private func keepWindow(_ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// #1731: the command fails in a new worktree: the Overview says so, can't be dismissed, and Fix Setup… opens the chat.
    func testAFailedSetupSaysSoAndOpensTheSetupChat() async throws {
        try installRecordedFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try daemon.scriptTerminalShell("exit 3")
        try await setUserSetting(.setupCommand, .string("npm ci"), of: seed.project.id)
        let created = try await daemon.withConnection { client, _ in
            try await client.request(.sessionCreate(
                SessionCreateParams(projectID: seed.project.id, name: "fix", workspace: .newWorktree(branch: nil, baseRef: nil))))
        }
        guard case .sessionCreated = created else { return XCTFail("no worktree session: \(created)") }
        launchApp()
        openProjectPage()
        XCTAssertTrue(element("project-setup-notice-title").waitForExistence(timeout: 20), "the Overview doesn't say that setup failed")
        XCTAssertTrue(noticeDetail().hasPrefix("“npm ci” ended with exit code 3 in “fix”."), noticeDetail())
        XCTAssertFalse(element("project-setup-notice-dismiss").exists, "what broke can be dismissed")
        XCTAssertFalse(element("project-setup-start").exists, "the first-time card shows too")
        keepWindow("setup-broken")
        element("project-setup-review").click()
        _ = try await waitForSetupTab(of: seed.project.id)
    }

    /// #1731: a file the setup relied on goes: a card that can be dismissed, for that change only.
    func testAnOutOfDateSetupCanBeDismissedUntilItChangesAgain() async throws {
        try installRecordedFakeClaude()
        let seed = try await daemon.seed(
            projectName: "demo", sessions: ["main"], committedFiles: ["package-lock.json": "{}", "Gemfile.lock": "GEM"])
        try await setUserSetting(.setupCopy, .strings([".env"]), of: seed.project.id)
        launchApp()
        openProjectPage()
        projectHeader().rightClick()
        let item = element("project-menu-set-up")
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the project's menu has no Set Up Project…")
        item.click()
        _ = try await waitForSetupTab(of: seed.project.id)
        // The person's answer opens the gate.
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("Save them")
        element("composer-send").click()
        _ = try await daemon.poll("the chat answered", timeout: .seconds(20)) {
            try await daemon.projects().first { $0.id == seed.project.id }?.setup?.answered == true ? true : nil
        }
        let workspace = try await daemon.projects().first { $0.id == seed.project.id }?.workspaceSessionID
        let tool = try await ToolConnectionHelper.connect(home: daemon.home)
        let recorded = try await tool.send(.projectRecordSetup(
            RecordSetupParams(sessionID: XCTUnwrap(workspace), files: ["package-lock.json", "Gemfile.lock"])))
        await tool.close()
        guard case .accepted = recorded else { return XCTFail("not recorded: \(recorded)") }

        element("tab-\(Surface.overview.id)").click()
        XCTAssertTrue(element("project-page").waitForExistence(timeout: 10))
        XCTAssertFalse(element("project-setup-notice-title").exists, "nothing changed yet")
        try FileManager.default.removeItem(at: seed.repo.appending(path: "package-lock.json"))
        let dismiss = element("project-setup-notice-dismiss")
        XCTAssertTrue(dismiss.waitForExistence(timeout: 20), "the Overview doesn't say that the setup may be out of date")
        XCTAssertEqual(noticeDetail(), "“package-lock.json” was removed since this project was set up.")
        keepWindow("setup-out-of-date")
        dismiss.click()
        waitUntilGone("project-setup-notice-title")
        try FileManager.default.removeItem(at: seed.repo.appending(path: "Gemfile.lock"))
        XCTAssertTrue(element("project-setup-notice-title").waitForExistence(timeout: 20), "another change says nothing")
    }
}
