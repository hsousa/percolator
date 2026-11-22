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

    /// The project header is the home's row once the home has been used: a home run by Codex in a Claude project is
    /// badged there ("Provider: Codex" in the header's label). No request makes a Codex home (`project.add` makes a
    /// Claude one), so the stopped daemon's state is edited to make it Codex's, with a conversation (used).
    /// The home is its own row (#892): a Codex home badges that row; the project header stays name-only.
    func testACodexHomeBadgesItsRow() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        daemon.kill()
        try setProvider("codex", of: seed.home, in: seed.project, conversationID: "c-home")
        try await daemon.start()
        launchApp()
        let row = homeRow()
        XCTAssertTrue(row.waitForExistence(timeout: 20), "no home row")
        let badged = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'Provider: Codex'"), object: row)
        XCTAssertEqual(XCTWaiter().wait(for: [badged], timeout: 10), .completed, "the row of a Codex home has no badge: \(row.label)")
        XCTAssertEqual(projectHeader().label, "demo", "the header took the home's badge")
    }
}
