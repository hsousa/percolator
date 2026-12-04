import XCTest

/// #1248: while the host waits to restart and holds new prompts, the phone says so, above the sessions list and on the
/// agent surface. Read-only: a paired device can't stop or release the daemon. The fixture's background command keeps
/// the drain waiting (`.backgroundTask`).
final class DaemonHoldingNoticeUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    func testAHoldingRestartShowsTheNoticeOnTheListAndTheAgent() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", fakeClaudeTurn: .backgroundTask))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-demo")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        let notice = element(app, "daemon-holding-notice")
        XCTAssertFalse(notice.exists, "a notice before any restart was asked")

        try await harness.restartWhenIdle(fixture)
        XCTAssertTrue(notice.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(notice.label.contains("restarts when its agents are idle. New prompts wait until then."), notice.label)

        row.tap()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element(app, "daemon-holding-notice").waitForExistence(timeout: 10), app.debugDescription)
    }
}
