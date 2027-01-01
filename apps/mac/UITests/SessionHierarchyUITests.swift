import PercolatorClient
import PercolatorProtocol
import XCTest

/// The session hierarchy in the sidebar (#704): an agent-made child nests under its parent, the parent's disclosure
/// hides and shows it, and Detach (always confirmed) makes it an ordinary top-level row.
final class SessionHierarchyUITests: PercolatorUITestCase {
    private var sessionRows: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "session-row-"))
    }

    /// The root session carries the project's name (`TestDaemon.seed`).
    private func childRow() -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND identifier != %@", "session-row-", "session-row-demo")
        ).firstMatch
    }

    private func spawnChild() async throws -> Session {
        try installRecordedFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent()
        let (client, _) = try await daemon.connect()
        try await client.prompt("hello", to: seed.root.agents[0].id)
        addTeardownBlock { await client.close() }
        let tool = try await ToolConnectionHelper.connect(home: daemon.home)
        addTeardownBlock { await tool.close() }
        let spawn = Request.sessionSpawn(SessionSpawnParams(sessionID: seed.root.id, prompt: "fix the flaky test", projectRoot: true))
        let answer = Task.detached { try await tool.send(spawn) }
        let once = app.buttons["spawn-approval-allow"]
        XCTAssertTrue(once.waitForExistence(timeout: 15), "the approval card never appeared")
        let armed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: once)
        XCTAssertEqual(XCTWaiter().wait(for: [armed], timeout: 15), .completed, "the buttons never armed")
        once.click()
        // Under the `ask` policy the spawn answers `spawnPending` and the Allow starts the child: read it back.
        _ = try await answer.value
        return try await daemon.poll("the spawned child", timeout: .seconds(15)) {
            try await self.daemon.withConnection { _, welcome in
                welcome.snapshot.sessions.first { $0.parentID == seed.root.id && $0.status != .creating }
            }
        }
    }

    func testTheParentCollapsesAndExpandsItsChild() async throws {
        _ = try await spawnChild()
        XCTAssertTrue(childRow().waitForExistence(timeout: 15), "the child row never appeared")
        let toggle = app.buttons["session-children-toggle-demo"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 15), "the parent has no disclosure")
        toggle.click()
        XCTAssertTrue(childRow().waitForNonExistence(timeout: 15), "the child stayed after collapsing")
        app.buttons["session-children-toggle-demo"].click()
        XCTAssertTrue(childRow().waitForExistence(timeout: 15), "the child never came back")
    }

    func testDetachAsksThenMakesTheChildATopLevelRow() async throws {
        _ = try await spawnChild()
        let child = childRow()
        XCTAssertTrue(child.waitForExistence(timeout: 15))
        child.rightClick()
        app.menuItems["Detach from “demo”"].firstMatch.click()
        // Cancel keeps it attached.
        let cancel = app.buttons["detach-cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 15), "the confirmation never appeared")
        cancel.click()
        XCTAssertTrue(app.buttons["session-children-toggle-demo"].exists, "Cancel detached the child")
        childRow().rightClick()
        app.menuItems["Detach from “demo”"].firstMatch.click()
        let confirm = app.buttons["detach-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 15))
        confirm.click()
        XCTAssertTrue(app.buttons["session-children-toggle-demo"].waitForNonExistence(timeout: 15), "the parent still has a child")
        XCTAssertTrue(childRow().exists, "the detached session left the sidebar")
        childRow().rightClick()
        XCTAssertFalse(app.menuItems["Detach from “demo”"].firstMatch.waitForExistence(timeout: 2), "a detached row still offers Detach")
    }
}
