import PercolatorProtocol
import XCTest

final class UnreadUITests: PercolatorUITestCase {
    /// The row is one combined element that macOS exposes as static text: its children's labels ("main, Unread") are
    /// its AXValue, not its label (AXDescription/AXTitle are empty), so the query reads `value`.
    private func waitForValue(_ identifier: String, containing text: String, present: Bool, timeout: TimeInterval = 20) {
        let predicate = NSPredicate(format: "value CONTAINS %@", text)
        let expectation = XCTNSPredicateExpectation(predicate: present ? predicate : NSCompoundPredicate(notPredicateWithSubpredicate: predicate), object: element(identifier))
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: timeout), .completed)
    }

    @MainActor func testAFinishedTurnInAnotherSessionShowsAnUnreadDotThatClearsWhenViewed() async throws {
        try installRecordedFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "other"])
        launchApp()
        XCTAssertTrue(element("session-row-other").waitForExistence(timeout: 20))
        element("session-row-other").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))

        // A turn finishes in `main` while the window shows `other`.
        let (client, _) = try await daemon.connect()
        defer { Task { await client.close() } }
        let agent = seed.sessions[0].agents[0].id
        let (_, events) = try await client.subscribe(agent: agent)
        try await client.prompt("hello", to: agent)
        for await streamed in events {
            if case .turnCompleted = streamed.event { break }
        }
        waitForValue("session-row-main", containing: "Unread", present: true)

        // Viewing it reads it.
        element("session-row-main").click()
        waitForValue("session-row-main", containing: "Unread", present: false)
    }
}
