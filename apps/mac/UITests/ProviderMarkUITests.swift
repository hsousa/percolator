import PercolatorProtocol
import XCTest

/// The provider mark (#230) is hidden while the host registers only one provider (the default `TestDaemon`: Claude).
final class ProviderMarkUITests: PercolatorUITestCase {
    func testASessionOfAnUnregisteredProviderShowsNoMarkWhileOnlyClaudeIsRegistered() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "other"])
        daemon.kill()
        let other = try XCTUnwrap(seed.sessions.first { $0.name == "other" }, "no other session")
        try setProvider("codex", of: other, in: seed.project)
        try await daemon.start()
        launchApp()
        let row = element("session-row-other")
        XCTAssertTrue(row.waitForExistence(timeout: 20), "no row for other")
        XCTAssertFalse(row.label.contains("Provider:"), "a mark shows with one provider: \(row.label)")
    }
}
