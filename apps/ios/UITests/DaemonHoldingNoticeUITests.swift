import XCTest

/// #1248, #1541: while the host waits to restart and holds new prompts, the phone says so, above the sessions list and
/// on the agent surface, in the shared notice card. Read-only: a paired device can't stop or release the daemon. The
/// fixture's background command keeps the drain waiting (`.backgroundTask`).
final class DaemonHoldingNoticeUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The agent tab has both notices: what waits for review shows, the restart behind "1 more". Neither offers an
    /// action, and the card covers no row at compact or regular width.
    func testAHoldingRestartShowsOnTheListAndSharesTheAgentsCardWithTrust() async throws {
        let fixture = try await startFixture(FixtureSpec(
            project: "demo", fakeClaudeTurn: .backgroundTask,
            committedConfig: #"{"terminals":[{"name":"build","command":"make"}]}"#))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-demo")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        let holding = element(app, "daemon-holding-notice"), trust = element(app, "trust-notice")
        XCTAssertFalse(holding.exists, "a notice before any restart was asked")

        try await harness.restartWhenIdle(fixture)
        XCTAssertTrue(holding.waitForExistence(timeout: 20), app.debugDescription)
        let words = holding.staticTexts.matching(
            NSPredicate(format: "label CONTAINS 'restarts when its agents are idle. New prompts wait until then.'")).firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(holding.buttons.count, 0, "a paired device can't act on the restart")
        let header = element(app, "project-header-demo")
        XCTAssertTrue(header.exists)
        XCTAssertGreaterThanOrEqual(header.frame.minY, holding.frame.maxY - 1, "the card covers the first row")
        attachScreenshot("list-compact")

        row.tap()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(trust.waitForExistence(timeout: 20), app.debugDescription)
        let more = element(app, "trust-notice-more")
        XCTAssertTrue(more.waitForExistence(timeout: 10), app.debugDescription)
        attachScreenshot("agent-compact")
        more.tap()
        XCTAssertTrue(holding.waitForExistence(timeout: 10), "\"1 more\" didn't show the restart")
        // By their middles: a selectable text's accessibility frame reaches past its row.
        XCTAssertGreaterThan(holding.frame.midY, trust.frame.midY, "the less serious notice isn't below")
        attachScreenshot("agent-compact-expanded")

        app.buttons["debug.sizeClass"].tap()
        XCTAssertTrue(header.waitForExistence(timeout: 10), "the list didn't show beside the detail")
        XCTAssertTrue(trust.waitForExistence(timeout: 10), app.debugDescription)
        attachScreenshot("regular")
    }

    /// The host goes: its state takes the place of its content, its notices included.
    func testAnUnreachableHostsNoticesGo() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", fakeClaudeTurn: .backgroundTask))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "session-row-demo").waitForExistence(timeout: 30))
        try await harness.restartWhenIdle(fixture)
        let holding = element(app, "daemon-holding-notice")
        XCTAssertTrue(holding.waitForExistence(timeout: 20), app.debugDescription)

        try await harness.stop(fixture)
        XCTAssertTrue(element(app, "host-state").waitForExistence(timeout: 30), "the host's state doesn't show")
        XCTAssertFalse(holding.exists, "an unreachable host's notice stayed")
    }
}
