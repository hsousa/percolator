import PercolatorClient
import PercolatorProtocol
import XCTest

/// Allow / Deny on a sidebar row (#195) and the row's accessibility structure while they show. The fake `claude` stops
/// its turn on the recorded `Bash` approval (`installPermissionFakeClaude`).
final class SidebarApprovalUITests: PercolatorUITestCase {
    /// Prompts `session` through the daemon, not the composer: the window stays on another session, so the transcript's
    /// own approval block (same `approval-*` ids) is never on screen.
    private func prompt(_ session: Session) async throws {
        let (client, _) = try await daemon.connect()
        try await client.prompt("make a file", to: session.agents[0].id)
        await client.close()
    }

    private func inSidebar(_ identifier: String) -> XCUIElement {
        element("sidebar").descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// XCUITest reads the row's id and combined label while Allow / Deny show, and the buttons are elements of their own
    /// (beside the row's text, hittable); a hovered header keeps its id, label and value, and its `+` is its own
    /// hittable element that opens New Session.
    func testARowWaitingOnApprovalAndAHoveredHeaderKeepTheirIdsAndLabelsBesideTheirButtons() async throws {
        try installPermissionFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        let row = element("session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        try await prompt(seed.sessions[1])

        let allow = inSidebar("approval-allow")
        XCTAssertTrue(allow.waitForExistence(timeout: 20), "the waiting row shows no Allow")
        let deny = inSidebar("approval-deny")
        XCTAssertTrue(deny.exists, "the waiting row shows no Deny")
        let waiting = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label BEGINSWITH 'feature, Waiting for approval' AND label CONTAINS 'Bash'"), object: row
        )
        XCTAssertEqual(XCTWaiter().wait(for: [waiting], timeout: 10), .completed, "the row's label is \"\(row.label)\"")
        XCTAssertTrue(allow.isHittable, "Allow isn't hittable")
        XCTAssertTrue(deny.isHittable, "Deny isn't hittable")
        XCTAssertGreaterThanOrEqual(allow.frame.minY, row.frame.maxY - 1, "Allow is inside the row's text element")
        XCTAssertEqual(row.descendants(matching: .button).count, 0, "the row's text element has controls inside it")

        // The header (a fresh home: minimal) hovered: `+` shows beside its text element, which keeps id, label, value.
        let header = projectHeader()
        header.hover()
        let plus = element("new-session-demo")
        XCTAssertTrue(plus.waitForExistence(timeout: 5), "hovering the header shows no +")
        XCTAssertTrue(plus.isHittable, "+ isn't hittable")
        XCTAssertEqual(header.label, "demo")
        XCTAssertEqual(header.value as? String, "default")
        XCTAssertEqual(header.descendants(matching: .button).count, 0, "the header's text element has controls inside it")
        openNewSession { plus.click() }
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("palette-new-session")
    }

    /// Waits for `feature`'s row to wait on approval, with Allow / Deny in the sidebar (the window stays on another session).
    private func waitingRow() async throws -> XCUIElement {
        try installPermissionFakeClaude(finishingOnAnswer: true)
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        let row = element("session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        try await prompt(seed.sessions[1])
        XCTAssertTrue(inSidebar("approval-allow").waitForExistence(timeout: 20), "the waiting row shows no Allow")
        XCTAssertTrue(inSidebar("approval-deny").exists, "the waiting row shows no Deny")
        assertWaiting(row)
        return row
    }

    private func assertWaiting(_ row: XCUIElement) {
        let waiting = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'Waiting for approval'"), object: row)
        XCTAssertEqual(XCTWaiter().wait(for: [waiting], timeout: 10), .completed, "the row's label is \"\(row.label)\"")
    }

    /// The conversation's own Allow (same id as the sidebar's), inside the agent surface; it appears once the session is shown.
    private func transcriptAllow() -> XCUIElement {
        element("agent-surface").descendants(matching: .any).matching(identifier: "approval-allow").firstMatch
    }

    private func assertAnswered(_ row: XCUIElement) {
        let gone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: inSidebar("approval-allow"))
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 20), .completed, "Allow is still in the sidebar")
        XCTAssertFalse(inSidebar("approval-deny").exists, "Deny is still in the sidebar")
        let notWaiting = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "NOT (label CONTAINS 'Waiting for approval')"), object: row)
        XCTAssertEqual(XCTWaiter().wait(for: [notWaiting], timeout: 20), .completed, "the row's label is \"\(row.label)\"")
        XCTAssertFalse(app.sheets.buttons["OK"].exists, "an error alert showed")
    }

    /// The `control_response` line the fake `claude` received, once it arrived.
    private func receivedAnswer() throws -> String {
        let file = daemon.home.appending(path: "permission-answer.txt")
        let arrived = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in FileManager.default.fileExists(atPath: file.path) }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [arrived], timeout: 20), .completed, "the agent received no answer")
        return try String(contentsOf: file, encoding: .utf8)
    }

    /// Allow on the row answers without opening the session: the buttons go and the row stops waiting.
    func testAllowOnTheSidebarRowAnswersTheApproval() async throws {
        let row = try await waitingRow()
        inSidebar("approval-allow").click()
        assertAnswered(row)
        let answer = try receivedAnswer()
        XCTAssertTrue(answer.contains(#""behavior":"allow""#), "the agent got: \(answer)")
    }

    func testDenyOnTheSidebarRowAnswersTheApproval() async throws {
        let row = try await waitingRow()
        inSidebar("approval-deny").click()
        assertAnswered(row)
        let answer = try receivedAnswer()
        XCTAssertTrue(answer.contains(#""behavior":"deny""#), "the agent got: \(answer)")
    }

    /// Answered in the conversation first: the sidebar's buttons go away, and no error shows.
    func testAnsweringInTheConversationRemovesTheSidebarButtons() async throws {
        let row = try await waitingRow()
        row.click()
        let button = transcriptAllow()
        XCTAssertTrue(button.waitForExistence(timeout: 15), "the conversation shows no Allow")
        button.click()
        assertAnswered(row)
    }

    /// #1280: the waiting session shown after another one's agent tab keeps its card on screen (on iOS a stray
    /// `onDisappear` released the agent's lease and its hidden session stopped publishing, #1194).
    func testTheCardStaysOnScreenShownAfterAnotherSession() async throws {
        let row = try await waitingRow()
        row.click()
        XCTAssertTrue(transcriptAllow().waitForExistence(timeout: 15), "the conversation shows no Allow")
        let demo = element("session-row-demo")
        XCTAssertTrue(demo.waitForExistence(timeout: 10), "no row for demo")
        demo.click()
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10), "demo shows no agent")
        row.click()
        let allow = transcriptAllow()
        XCTAssertTrue(allow.waitForExistence(timeout: 15), "the card didn't come back")
        XCTAssertFalse(allow.waitForNonExistence(timeout: 3), "the card went while on screen")
    }

    /// The card goes with the answer and the call's own row carries the mark (#941): Allowed, or Denied.
    func testTheAnsweredCallCarriesItsMark() async throws {
        let row = try await waitingRow()
        row.click()
        let allow = transcriptAllow()
        XCTAssertTrue(allow.waitForExistence(timeout: 15), "the conversation shows no Allow")
        XCTAssertTrue(element("approval-card").exists, "the approval is no card in the transcript")
        allow.click()
        assertAnswered(row)
        XCTAssertTrue(element("approval-card").waitForNonExistence(timeout: 15), "the card stayed after the answer")
        // The answered turn ended: its calls are folded (#1508).
        openTurnFolds(in: element("agent-surface"))
        let marked = element("agent-surface").descendants(matching: .any).matching(
            // A Bash call's row is titled by its command.
            NSPredicate(format: "label CONTAINS 'made-by-bash' AND label CONTAINS 'Allowed'")).firstMatch
        XCTAssertTrue(marked.waitForExistence(timeout: 15), "the answered call shows no Allowed mark")
    }
}
