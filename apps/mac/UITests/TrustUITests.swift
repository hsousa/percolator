import PercolatorProtocol
import XCTest

final class TrustUITests: PercolatorUITestCase {
    static let config = #"{"terminals":[{"name":"build","command":"make"}]}"#

    func testBannerReviewApproveThenChangedAfterTheRepoEditsThenRevoke() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "other"], committedConfig: Self.config)
        launchApp()
        selectRoot(timeout: 20)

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
            .projectTrust(ProjectTrustTarget(projectID: seed.project.id))
        ) else {
            return XCTFail("expected trust status")
        }
        XCTAssertEqual(trusted.state, .trusted)

        // The repo's commands change: trust is dropped when the window next looks (selecting a session re-reads it).
        try #"{"terminals":[{"name":"build","command":"make all"}]}"#.write(
            to: seed.repo.appending(path: ".percolator.json"), atomically: true, encoding: .utf8
        )
        element("session-row-other").click()
        selectRoot()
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

    /// A committed `.claude/settings.json` is reviewed as a file: its contents before the first approval, what changed after (#744).
    func testAClaudeSettingsFileShowsItsContentsThenWhatChanged() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "other"])
        let settings = seed.repo.appending(path: ".claude/settings.json")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"hooks": {}}"#.write(to: settings, atomically: true, encoding: .utf8)
        launchApp()
        selectRoot(timeout: 20)

        XCTAssertTrue(element("trust-banner").waitForExistence(timeout: 10))
        element("trust-review-button").click()
        XCTAssertTrue(element("trust-file-row-.claude/settings.json").waitForExistence(timeout: 5))
        XCTAssertEqual(element("trust-approve").label, "Trust These Files")
        XCTAssertFalse(element("trust-item-contents").exists)
        element("trust-file-toggle-.claude/settings.json").click()
        XCTAssertTrue(element("trust-file-contents-.claude/settings.json").waitForExistence(timeout: 5))
        element("trust-approve").click()
        XCTAssertTrue(element("trust-banner").waitForNonExistence(timeout: 10))

        // The file changes: the review shows the change against the approved copy.
        try #"{"hooks": {"SessionStart": []}}"#.write(to: settings, atomically: true, encoding: .utf8)
        element("session-row-other").click()
        selectRoot()
        XCTAssertTrue(element("trust-banner").waitForExistence(timeout: 10))
        element("trust-review-button").click()
        XCTAssertTrue(element("trust-changed-note").waitForExistence(timeout: 5))
        element("trust-file-toggle-.claude/settings.json").click()
        XCTAssertTrue(element("trust-file-diff-.claude/settings.json").waitForExistence(timeout: 5))
        app.buttons["Not Now"].click()
        XCTAssertTrue(element("trust-review").waitForNonExistence(timeout: 5))
    }

    func testAProjectWithoutCommittedCommandsShowsNoBanner() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        // The banner view shows a marker once the daemon has answered; only then is absence meaningful.
        XCTAssertTrue(element("trust-status-loaded").waitForExistence(timeout: 10))
        XCTAssertFalse(element("trust-banner").exists)
    }

    /// The reported case (#1271): the project folder has no Claude settings (it is behind), a worktree session's checkout
    /// has one. Its agents launch without it, so the session shows the banner and its review approves that file.
    func testAWorktreeSessionShowsAndApprovesItsOwnClaudeSettings() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        guard case let .worktree(path, _, _, _) = seed.sessions[1].workspace else { return XCTFail("expected a worktree") }
        let settings = URL(fileURLWithPath: path).appending(path: ".claude/settings.json")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"permissions": {"allow": ["Bash(ls)"]}}"#.write(to: settings, atomically: true, encoding: .utf8)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("trust-status-loaded").waitForExistence(timeout: 10))
        XCTAssertFalse(element("trust-banner").exists)

        element("session-row-feature").click()
        XCTAssertTrue(element("trust-banner").waitForExistence(timeout: 10))
        let cost = NSPredicate(format: "label CONTAINS 'CLAUDE.md' OR value CONTAINS 'CLAUDE.md'")
        XCTAssertTrue(app.staticTexts.matching(cost).firstMatch.waitForExistence(timeout: 5))
        element("trust-review-button").click()
        XCTAssertTrue(element("trust-file-row-.claude/settings.json").waitForExistence(timeout: 5))
        element("trust-approve").click()
        XCTAssertTrue(element("trust-banner").waitForNonExistence(timeout: 10))

        let (client, _) = try await daemon.connect()
        defer { Task { await client.close() } }
        guard case let .projectTrust(status) = try await client.request(
            .projectTrust(ProjectTrustTarget(projectID: seed.project.id, sessionID: seed.sessions[1].id))
        ) else {
            return XCTFail("expected trust status")
        }
        XCTAssertEqual(status.state, .trusted)
    }
}
