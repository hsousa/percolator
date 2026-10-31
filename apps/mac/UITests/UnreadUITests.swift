import PercolatorProtocol
import XCTest

final class UnreadUITests: PercolatorUITestCase {
    /// The row is one combined element that macOS exposes as static text: its children's labels ("other, Unread") are
    /// its AXValue, not its label (AXDescription/AXTitle are empty), so the query reads `value`.
    private func waitForValue(_ identifier: String, containing text: String, present: Bool, timeout: TimeInterval = 20) {
        let predicate = NSPredicate(format: "value CONTAINS %@", text)
        let expectation = XCTNSPredicateExpectation(predicate: present ? predicate : NSCompoundPredicate(notPredicateWithSubpredicate: predicate), object: element(identifier))
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: timeout), .completed)
    }

    func testAFinishedTurnInAnotherSessionShowsAnUnreadDotThatClearsWhenViewed() async throws {
        try installRecordedFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "other"])
        launchApp()
        // The window shows the home (the project header); the turn runs in the `other` worktree, whose row is read.
        selectHome(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        waitForHomeTitle()

        // A turn finishes in `other` while the window shows the home.
        let (client, _) = try await daemon.connect()
        defer { Task { await client.close() } }
        let agent = seed.sessions[1].agents[0].id
        let (_, events) = try await client.subscribe(agent: agent)
        try await client.prompt("hello", to: agent)
        for await streamed in events {
            if case .turnCompleted = streamed.event { break }
        }
        waitForValue("session-row-other", containing: "Unread", present: true)

        // Viewing it reads it.
        element("session-row-other").click()
        waitForValue("session-row-other", containing: "Unread", present: false)
    }
}
