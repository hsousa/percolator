import PercolatorClient
import PercolatorProtocol
import XCTest

/// `session.report` from an agent (#698): the agent's `.tool` connection reports its own session; the sidebar row's
/// state glyph shows the outcome (in its accessibility label, with the summary) while the session is idle, and the next
/// turn clears it.
final class SessionReportUITests: PercolatorUITestCase {
    private var sessionRows: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "session-row-"))
    }

    private func waitForLabel(containing text: String, present: Bool, timeout: TimeInterval = 15) -> Bool {
        let format = present ? "label CONTAINS %@" : "NOT (label CONTAINS %@)"
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format, text), object: sessionRows.firstMatch)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    func testAReportShowsOnTheRowAndTheNextTurnClearsIt() async throws {
        try installRecordedFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent()
        let (client, _) = try await daemon.connect()
        let agent = seed.root.agents[0].id
        try await client.prompt("hello", to: agent)
        let tool = try await ToolConnectionHelper.connect(home: daemon.home)
        addTeardownBlock { await tool.close() }

        let answer = try await tool.send(.sessionReport(SessionReportParams(sessionID: seed.root.id, state: .blocked, summary: "needs the API key")))
        if case .failure(let error) = answer { XCTFail("session.report refused: \(error.code) \(error.message)") }
        XCTAssertTrue(sessionRows.firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(waitForLabel(containing: "Blocked, needs the API key", present: true), "the row never showed the report")

        try await client.prompt("go on", to: agent)
        XCTAssertTrue(waitForLabel(containing: "Blocked", present: false), "the next turn didn't clear the report")
        await client.close()
    }
}
