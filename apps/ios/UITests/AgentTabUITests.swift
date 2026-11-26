import XCTest

/// The agent tab (#982) against a fixture whose agent has run the recorded turn: the shared surface shows the
/// transcript, and is back after another tab was shown.
final class AgentTabUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func transcriptText(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.scrollViews["transcript"].firstMatch.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    func testTheTranscriptShowsTheTurnAndIsBackAfterAnotherTab() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", fakeClaudeTurn: true))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-demo")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()

        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(transcriptText(app, containing: "Say hello to the phone").waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(transcriptText(app, containing: "Hello from Claude").waitForExistence(timeout: 10), app.debugDescription)

        // Files (opened in Side, shown at compact), then back to the agent: its lease is taken again.
        element(app, "workspace.tabs").tap()
        element(app, "workspace.newTab").tap()
        XCTAssertTrue(element(app, "workspace.newTab.kind.files").waitForExistence(timeout: 5))
        element(app, "workspace.newTab.kind.files").tap()
        XCTAssertTrue(element(app, "workspace.placeholder").waitForExistence(timeout: 10))
        element(app, "workspace.tabs").tap()
        let agent = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "workspace-tab-agent:")).firstMatch
        XCTAssertTrue(agent.waitForExistence(timeout: 5))
        agent.tap()
        XCTAssertTrue(transcriptText(app, containing: "Hello from Claude").waitForExistence(timeout: 10), app.debugDescription)
    }
}
