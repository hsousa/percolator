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
}
