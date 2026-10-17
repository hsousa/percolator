import PercolatorProtocol
import XCTest

final class TrustUITests: PercolatorUITestCase {
    static let config = #"{"terminals":[{"name":"build","command":"make"}]}"#

    @MainActor func testBannerReviewApproveThenChangedAfterTheRepoEditsThenRevoke() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "other"], committedConfig: Self.config)
        launchApp()
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()

        // Untrusted: banner, review sheet lists what the repo wants to run.
        XCTAssertTrue(element("trust-banner").waitForExistence(timeout: 10))
        element("trust-review-button").click()
        XCTAssertTrue(element("trust-review").waitForExistence(timeout: 5))
        XCTAssertTrue(element("trust-item-terminals.build.command").exists)
        element("trust-approve").click()
        XCTAssertTrue(element("trust-banner").waitForNonExistence(timeout: 10))

        let (client, _) = try await daemon.connect()
        defer { Task { await client.close() } }
        guard case let .projectTrust(trusted) = try await client.request(
            .projectTrust(ProjectTarget(projectID: seed.project.id))
        ) else {
            return XCTFail("expected trust status")
        }
        XCTAssertEqual(trusted.state, .trusted)

        // The repo's commands change: trust is dropped when the window next looks (selecting a session re-reads it).
        try #"{"terminals":[{"name":"build","command":"make all"}]}"#.write(
            to: seed.repo.appending(path: ".percolator.json"), atomically: true, encoding: .utf8
        )
        element("session-row-other").click()
        element("session-row-main").click()
        XCTAssertTrue(element("trust-banner").waitForExistence(timeout: 10))
        element("trust-review-button").click()
        XCTAssertTrue(element("trust-changed-note").waitForExistence(timeout: 5))
        element("trust-approve").click()
        XCTAssertTrue(element("trust-banner").waitForNonExistence(timeout: 10))

        // Revoke from the project's context menu.
        element("project-header-demo").rightClick()
        app.menuItems["Revoke Trust"].click()
        XCTAssertTrue(element("trust-banner").waitForExistence(timeout: 10))
    }

    @MainActor func testAProjectWithoutCommittedCommandsShowsNoBanner() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        // The workspace reports "trust-loaded" once the daemon has answered; only then is absence meaningful.
        let loaded = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "trust-loaded"), object: element("workspace")
        )
        XCTAssertEqual(XCTWaiter().wait(for: [loaded], timeout: 10), .completed)
        XCTAssertFalse(element("trust-banner").exists)
    }
}
