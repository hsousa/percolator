import PercolatorClient
import PercolatorProtocol
import XCTest

/// Spawn plans (#1069, ADR 0032): an agent's `.tool` connection declares a plan or asks for a child; the call answers at
/// once and the card appears in the asking session's surface. Allow starts what it covers; Deny ends the plan.
final class SpawnApprovalUITests: PercolatorUITestCase {
    private var sessionRows: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "session-row-"))
    }

    private func waitUntilEnabled(_ button: XCUIElement, _ message: String) {
        let armed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: button)
        XCTAssertEqual(XCTWaiter().wait(for: [armed], timeout: 15), .completed, message)
    }

    private func waitForRows(atLeast count: Int, _ message: String) {
        let enough = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count >= %d", count), object: sessionRows)
        XCTAssertEqual(XCTWaiter().wait(for: [enough], timeout: 15), .completed, message)
    }

    func testAllowStartsTheWaitingChildAndDenyEndsThePlan() async throws {
        try installRecordedFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent()
        // The agent must run for its MCP config (the tool token) to exist.
        let (client, _) = try await daemon.connect()
        try await client.prompt("hello", to: seed.root.agents[0].id)
        addTeardownBlock { await client.close() }
        let tool = try await ToolConnectionHelper.connect(home: daemon.home)
        addTeardownBlock { await tool.close() }
        let spawn = Request.sessionSpawn(SessionSpawnParams(sessionID: seed.root.id, prompt: "fix the flaky test", projectRoot: true))

        guard case .spawnPending = try await tool.send(spawn) else { return XCTFail("a plan-less spawn must wait for the person") }
        let card = app.descendants(matching: .any)["spawn-approval"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15), "the plan card never appeared")
        let allow = app.buttons["spawn-approval-allow"]
        waitUntilEnabled(allow, "the buttons never armed")
        allow.click()
        XCTAssertTrue(card.waitForNonExistence(timeout: 15), "the card stayed after the answer")
        waitForRows(atLeast: 2, "the allowed child never appeared")

        let plan = Request.sessionPlan(SessionPlanParams(
            sessionID: seed.root.id, summary: "two parts", mode: .parallel,
            items: [SpawnPlanDraftItem(title: "part one", purpose: "p"), SpawnPlanDraftItem(title: "part two", purpose: "q")]
        ))
        guard case .spawnPlan = try await tool.send(plan) else { return XCTFail("the plan wasn't stored") }
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["spawn-approval-allow"].waitForExistence(timeout: 5))
        let allowLabel = app.buttons["spawn-approval-allow"].label
        XCTAssertTrue(allowLabel.contains("Allow 2"), "the plan's Allow names its two sessions: \(allowLabel)")
        let deny = app.buttons["spawn-approval-deny"]
        waitUntilEnabled(deny, "the buttons never armed again")
        let rows = sessionRows.count
        deny.click()
        XCTAssertTrue(card.waitForNonExistence(timeout: 15), "the denied plan's card stayed")
        let children = try await daemon.sessions().filter { $0.parentID == seed.root.id }.count
        XCTAssertEqual(children, 1, "a denied plan starts nothing")
        XCTAssertEqual(sessionRows.count, rows)
    }
}
