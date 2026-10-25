import XCTest

final class ResumeUITests: PercolatorUITestCase {
    private func send(_ text: String) {
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText(text)
        element("composer-send").click()
    }

    /// A crash of the daemon (SIGKILL, restarted as launchd would) ends Claude with it; the next prompt starts it again
    /// with `--resume <the first run's session id>` instead of a fresh `--session-id`.
    func testTheNextPromptAfterADaemonRestartResumesTheClaudeSession() async throws {
        try installResumeFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        send("first")
        XCTAssertTrue(app.staticTexts["First turn."].waitForExistence(timeout: 20))

        daemon.kill()
        XCTAssertTrue(element("connection-banner").waitForExistence(timeout: 20))
        try await daemon.start()
        XCTAssertTrue(element("connection-banner").waitForNonExistence(timeout: 40))

        send("second")
        XCTAssertTrue(
            app.staticTexts["Resumed turn."].waitForExistence(timeout: 30),
            "launches: \(resumeFakeClaudeLaunches()); static texts: \(app.staticTexts.allElementsBoundByIndex.map(\.label))"
        )

        let launches = resumeFakeClaudeLaunches()
        XCTAssertEqual(launches.count, 2, "one launch per run, got \(launches)")
        let start = launches[0].components(separatedBy: " ")
        let resume = launches[1].components(separatedBy: " ")
        let sessionID = try XCTUnwrap(start.firstIndex(of: "--session-id").map { start[$0 + 1] })
        XCTAssertFalse(start.contains("--resume"))
        XCTAssertEqual(resume.firstIndex(of: "--resume").map { resume[$0 + 1] }, sessionID)
        XCTAssertFalse(resume.contains("--session-id"))
    }
}
