import PercolatorProtocol
import XCTest

/// The provider badge on sidebar rows (#222) and its client preference. The second provider is the harness's
/// Claude-backed "Codex" (`extraProviders`).
final class ProviderBadgeUITests: PercolatorUITestCase {
    override func makeDaemon() throws -> TestDaemon { try TestDaemon(extraProviders: ["codex"]) }

    func testASettingsPickerExistsAndAClaudeSessionShowsNoBadgeByDefault() async throws {
        // "main" is the project's home (its header, not a `session-row-`): the row under test is a second session.
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "other"])
        launchApp()
        let row = element("session-row-other")
        XCTAssertTrue(row.waitForExistence(timeout: 20), "no row for other")
        // Default mode (When different from the project default): a Claude session in a Claude project has no badge.
        XCTAssertFalse(element("session-provider-claude").exists, "a Claude session shows a provider badge by default")
        XCTAssertFalse(row.label.contains("Provider:"), "the row says a provider: \(row.label)")

        openSettings(tab: "General", pane: "settings-provider-badge")
        XCTAssertTrue(element("settings-provider-badge").exists)
    }

    func testACodexSessionInAClaudeProjectIsBadgedUntilTheModeIsNever() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "claudeone"])
        _ = try await daemon.createSession(in: seed.project, name: "cdx", provider: "codex")
        launchApp()
        let codex = element("session-row-cdx")
        XCTAssertTrue(codex.waitForExistence(timeout: 20), "no row for cdx")
        let hasBadge = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'Provider: Codex'"), object: codex)
        XCTAssertEqual(XCTWaiter().wait(for: [hasBadge], timeout: 10), .completed, "the Codex row's label is \"\(codex.label)\"")
        XCTAssertFalse(element("session-row-claudeone").label.contains("Provider:"), "a Claude session is badged")

        openSettings(tab: "General", pane: "settings-provider-badge")
        element("settings-provider-badge").click()
        let never = app.menuItems["Never"]
        XCTAssertTrue(never.waitForExistence(timeout: 5))
        never.click()
        closeSettings(pane: "settings-provider-badge")

        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "NOT (label CONTAINS 'Provider:')"), object: codex)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed, "the badge stays under Never: \"\(codex.label)\"")
    }

    /// The project header is the home's row: a home run by Codex in a Claude project is badged there. No request makes a
    /// Codex home (`project.add` makes a Claude one), so the stopped daemon's state is edited to make it Codex's.
    func testACodexHomeBadgesTheProjectHeader() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        daemon.kill()
        try setProvider("codex", of: seed.home, in: seed.project)
        try await daemon.start()
        launchApp()
        XCTAssertTrue(element("project-header-demo").waitForExistence(timeout: 20), "no project header")
        XCTAssertTrue(element("session-provider-codex").waitForExistence(timeout: 10), "the header of a Codex home has no badge")
        XCTAssertFalse(element("session-provider-claude").exists, "a Claude badge shows")
    }

    /// Rewrites `session`'s agents in the stopped daemon's `sessions.json` to run `provider`.
    private func setProvider(_ provider: String, of session: Session, in project: Project) throws {
        let url = daemon.home.appending(path: "projects").appending(path: project.id.local).appending(path: "sessions.json")
        let data = try Data(contentsOf: url)
        var file = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any], "sessions.json isn't an object")
        var sessions = try XCTUnwrap(file["sessions"] as? [[String: Any]], "sessions.json has no sessions")
        let index = try XCTUnwrap(sessions.firstIndex { $0["id"] as? String == session.id.description }, "no home in sessions.json")
        var agents = try XCTUnwrap(sessions[index]["agents"] as? [[String: Any]], "the home has no agents")
        XCTAssertFalse(agents.isEmpty, "the home has no agent")
        for agent in agents.indices { agents[agent]["provider"] = provider }
        sessions[index]["agents"] = agents
        file["sessions"] = sessions
        try JSONSerialization.data(withJSONObject: file).write(to: url)
    }
}
