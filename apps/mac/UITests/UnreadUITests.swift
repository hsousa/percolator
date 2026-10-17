import PercolatorProtocol
import XCTest

final class UnreadUITests: PercolatorUITestCase {
    private func waitForLabel(_ identifier: String, containing text: String, present: Bool, timeout: TimeInterval = 20) {
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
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
        waitForLabel("session-row-main", containing: "Unread", present: true)

        // Viewing it reads it.
        element("session-row-main").click()
        waitForLabel("session-row-main", containing: "Unread", present: false)
    }
}
