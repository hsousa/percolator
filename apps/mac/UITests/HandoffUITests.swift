import PercolatorProtocol
import XCTest

final class HandoffUITests: PercolatorUITestCase {
    func testOpeningTheAgentInATerminalShowsTheBannerAndReturningRestoresTheComposer() async throws {
        try installRecordedFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        // One turn first, so the agent has a Claude session to resume.
        let (client, _) = try await daemon.connect()
        defer { Task { await client.close() } }
        let agent = seed.sessions[0].agents[0].id
        let (_, events) = try await client.subscribe(agent: agent)
        try await client.prompt("hello", to: agent)
        for await streamed in events { if case .turnCompleted = streamed.event { break } }

        launchApp()
        selectHomeAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        XCTAssertTrue(element("composer-field").waitForExistence(timeout: 10))
        XCTAssertTrue(element("composer-field").isEnabled)

        app.typeKey("t", modifierFlags: [.command, .shift])
        XCTAssertTrue(element("handoff-banner").waitForExistence(timeout: 20))
        XCTAssertTrue(element("terminal-surface").waitForExistence(timeout: 30)) // the new terminal tab is selected
        XCTAssertFalse(element("composer-field").isEnabled)

        element("handoff-return").click()
        XCTAssertTrue(element("return-confirm").waitForExistence(timeout: 10))
        element("return-confirm").click()
        waitUntilGone("handoff-banner")
        XCTAssertTrue(element("composer-field").isEnabled)
    }
}
