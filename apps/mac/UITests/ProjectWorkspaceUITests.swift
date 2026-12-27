import PercolatorClient
import PercolatorProtocol
import XCTest

/// A project's workspace (#1635, ADR 0067): its tabs and regions, Overview first and fixed.
final class ProjectWorkspaceUITests: PercolatorUITestCase {
    override var restoresWindows: Bool { true }

    private func workspaceTabs(_ kind: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "tab-\(kind):")).firstMatch
    }

    /// Tabs opened in a project stay its own, and are back after the app restarts.
    func testAProjectsTabsStayWithItAcrossASessionAndARelaunch() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        openProjectPage()
        waitForWindowTitle("demo")
        let overview = element("tab-\(Surface.overview.id)")
        XCTAssertTrue(overview.waitForExistence(timeout: 10), "no Overview tab")
        XCTAssertFalse(element("tab-close-\(Surface.overview.id)").exists, "Overview has a close button")

        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))
        newTerminal()
        XCTAssertTrue(workspaceTabs("terminal").waitForExistence(timeout: 10))
        XCTAssertTrue(element("project-page").exists, "Overview left main")

        element("session-row-feature").click()
        waitForWindowTitle("feature")
        waitUntilGone("tab-diff")
        XCTAssertFalse(element("tab-\(Surface.overview.id)").exists, "a session has an Overview")
        projectHeader().click()
        waitForWindowTitle("demo")
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10), "the project's Diff tab is gone")
        XCTAssertTrue(workspaceTabs("terminal").exists, "the project's terminal is gone")

        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 20))
        launchApp()
        waitForWindowTitle("demo", timeout: 20)
        XCTAssertTrue(element("tab-\(Surface.overview.id)").waitForExistence(timeout: 10))
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10), "the Diff tab isn't back")
        XCTAssertTrue(workspaceTabs("terminal").waitForExistence(timeout: 10), "the terminal isn't back")
    }

    /// A chat in the project that waits says so on the project's row; closed, Overview reopens it.
    func testAWaitingChatShowsOnTheProjectsRowAndAClosedOneReopens() async throws {
        try installPermissionFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let workspace = try XCTUnwrap(seed.project.workspaceSessionID)
        launchApp()
        selectRoot()
        waitForRootTitle()
        let created = try await daemon.withConnection { client, _ in
            try await client.request(.agentCreate(AgentCreateParams(sessionID: workspace, prompt: "make a file")))
        }
        guard case .sessionCreated(let answer) = created, let agent = answer.agentID ?? answer.session.agents.first?.id else {
            return XCTFail("no agent: \(created)")
        }
        let header = projectHeader()
        let waiting = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label BEGINSWITH 'demo, Waiting for approval'"), object: header)
        XCTAssertEqual(XCTWaiter().wait(for: [waiting], timeout: 20), .completed, "the header's label is \"\(header.label)\"")

        header.click()
        let tab = element("tab-agent:\(agent.description)")
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "the chat has no tab")
        _ = try await daemon.withConnection { client, _ in
            try await client.request(.agentClose(AgentCloseParams(agentID: agent, force: true)))
        }
        waitUntilGone("tab-agent:\(agent.description)")
        let reopen = element("project-reopen-chat-\(agent.description)")
        XCTAssertTrue(reopen.waitForExistence(timeout: 10), "Overview doesn't list the closed chat")
        reopen.click()
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "the chat didn't come back")
        waitUntilGone("project-reopen-chat-\(agent.description)")
    }
}
