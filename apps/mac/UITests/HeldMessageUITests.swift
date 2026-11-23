import PercolatorClient
import PercolatorProtocol
import XCTest

/// `session.send` past the rate limit (#701): the 21st message in an hour is held, its card appears in the SENDING session's
/// surface, and Release / Drop answer it (the card goes away; Release hands the message to the recipient).
final class HeldMessageUITests: PercolatorUITestCase {
    private func waitUntilEnabled(_ button: XCUIElement, _ message: String) {
        let armed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: button)
        XCTAssertEqual(XCTWaiter().wait(for: [armed], timeout: 15), .completed, message)
    }

    func testAHeldMessageIsReleasedAndTheNextOneDropped() async throws {
        try installRecordedFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "other"])
        launchApp()
        selectRootAgent()
        // The agent must run for its MCP config (the tool token) to exist.
        let (client, _) = try await daemon.connect()
        try await client.prompt("hello", to: seed.root.agents[0].id)
        addTeardownBlock { await client.close() }
        let tool = try await ToolConnectionHelper.connect(home: daemon.home)
        addTeardownBlock { await tool.close() }
        let other = seed.sessions[1]
        func send(_ text: String) -> Request {
            .sessionSend(SessionSendParams(sessionID: seed.root.id, to: other.id, text: text))
        }

        // Twenty messages go through (the first starts the other session's turn, the rest queue behind it).
        for index in 1...MessageGuardLimits.perWindow {
            guard case .sessionSent(let sent) = try await tool.send(send("note \(index)")) else { return XCTFail("note \(index) wasn't answered") }
            XCTAssertNotEqual(sent.status, .held, "note \(index) was held too early")
        }

        // Detached: the XCUI waits below block the main actor.
        guard case .sessionSent(let held) = try await tool.send(send("one too many")) else { return XCTFail("the 21st wasn't answered") }
        XCTAssertEqual(held.status, .held)
        let card = app.descendants(matching: .any)["held-message"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15), "the held card never appeared")
        let release = app.buttons["held-message-release"]
        waitUntilEnabled(release, "the buttons never armed")
        release.click()
        XCTAssertTrue(card.waitForNonExistence(timeout: 15), "the card stayed after Release")

        guard case .sessionSent(let again) = try await tool.send(send("and another")) else { return XCTFail("the next wasn't answered") }
        XCTAssertEqual(again.status, .held)
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        let drop = app.buttons["held-message-drop"]
        waitUntilEnabled(drop, "the buttons never armed again")
        drop.click()
        XCTAssertTrue(card.waitForNonExistence(timeout: 15), "the card stayed after Drop")
    }
}

/// The daemon's per-window send limit, repeated here because UI tests can't import Core.
private enum MessageGuardLimits {
    static let perWindow = 20
}
