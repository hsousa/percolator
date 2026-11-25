import PercolatorClient
import PercolatorProtocol
import XCTest

/// `session.spawn` from an agent (#699): the agent's `.tool` connection asks for a child session, the card appears in the
/// asking session's surface, and Allow makes the child (the tool's request then answers `.sessionCreated`).
final class SpawnApprovalUITests: PercolatorUITestCase {
    private var sessionRows: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "session-row-"))
    }

    private func waitUntilEnabled(_ button: XCUIElement, _ message: String) {
        let armed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: button)
        XCTAssertEqual(XCTWaiter().wait(for: [armed], timeout: 15), .completed, message)
    }

    private func setSpawnBudget(_ total: Int) throws {
        let url = daemon.home.appending(path: "config.json")
        var config = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var sessions = config["sessions"] as? [String: Any] ?? [:]
        sessions["spawnBudget"] = total
        config["sessions"] = sessions
        try JSONSerialization.data(withJSONObject: config).write(to: url, options: .atomic)
    }

    func testAllowOnceCreatesTheChildAndDenyRefusesTheNext() async throws {
        try installRecordedFakeClaude()
        // A budget of one (ADR 0023): the allowed spawn uses it up, so the next one asks again.
        try setSpawnBudget(1)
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

        // Detached: the XCUI waits below block the main actor.
        let first = Task.detached { try await tool.send(spawn) }
        let card = app.descendants(matching: .any)["spawn-approval"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15), "the approval card never appeared")
        let once = app.buttons["spawn-approval-allow"]
        waitUntilEnabled(once, "the buttons never armed")
        once.click()
        guard case .sessionCreated(let created) = try await first.value else { return XCTFail("the spawn wasn't answered with a created session") }
        XCTAssertEqual(created.session.parentID, seed.root.id)
        XCTAssertTrue(card.waitForNonExistence(timeout: 15), "the card stayed after the answer")

        let second = Task.detached { try await tool.send(spawn) }
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        let deny = app.buttons["spawn-approval-deny"]
        waitUntilEnabled(deny, "the buttons never armed again")
        deny.click()
        guard case .failure(let error) = try await second.value else { return XCTFail("a denied spawn must fail") }
        XCTAssertEqual(error.code, .personDenied)
        XCTAssertGreaterThanOrEqual(sessionRows.count, 2)
    }
}
