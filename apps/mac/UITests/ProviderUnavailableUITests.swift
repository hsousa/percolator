import PercolatorProtocol
import XCTest

/// An agent whose provider can't run on the host (#235): the composer is disabled, the banner says why and offers
/// New Session… and Archive…. The harness's real Codex is unavailable (`TestDaemon.codexOff`: its binary doesn't exist),
/// so a session edited to run Codex while the daemon is down (`setProvider`) is that agent.
final class ProviderUnavailableUITests: PercolatorUITestCase {
    /// Seeds "demo" with a second session "work" run by the unavailable Codex, launches, and selects it.
    private func launchOnUnavailableCodex() async throws -> TestDaemon.Seed {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "work"])
        daemon.kill()
        try setProvider("codex", of: seed.sessions[1], in: seed.project)
        try await daemon.start()
        launchApp()
        let row = element("session-row-work")
        XCTAssertTrue(row.waitForExistence(timeout: 20), "no row for work")
        row.click()
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10), "work shows no agent surface")
        return seed
    }

    func testTheComposerIsDisabledAndTheBannerSaysWhy() async throws {
        _ = try await launchOnUnavailableCodex()
        XCTAssertTrue(element("provider-unavailable-banner").waitForExistence(timeout: 10), "no unavailable-provider banner")
        let reason = element("provider-unavailable-reason")
        XCTAssertTrue(reason.exists, "the banner has no reason")
        let text = reason.label + " " + (reason.value as? String ?? "")
        XCTAssertTrue(text.contains("Codex"), "the banner doesn't name Codex: \(text)")
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertFalse(field.isEnabled, "the composer takes prompts for an unavailable provider")
        XCTAssertFalse(element("composer-send").isEnabled, "Send is enabled for an unavailable provider")
    }

    func testNewSessionOpensOnTheSameProjectWithNoPriorPrompt() async throws {
        _ = try await launchOnUnavailableCodex()
        let newSession = element("provider-unavailable-new-session")
        XCTAssertTrue(newSession.waitForExistence(timeout: 10), "no New Session… on the banner")
        newSession.click()
        let prompt = element("new-session-prompt")
        XCTAssertTrue(prompt.waitForExistence(timeout: 5), "New Session didn't open")
        // Nothing was ever sent on the Codex agent: the prompt opens empty.
        XCTAssertEqual(prompt.value as? String ?? "", "")
        element("new-session-cancel").click()
        waitUntilGone("new-session-prompt")
    }

    func testArchiveAsksFirstThenArchives() async throws {
        let seed = try await launchOnUnavailableCodex()
        let archive = element("provider-unavailable-archive")
        XCTAssertTrue(archive.waitForExistence(timeout: 10), "no Archive… on the banner")
        archive.click()
        let sheet = app.sheets.firstMatch
        let container = sheet.waitForExistence(timeout: 5) ? sheet : app.dialogs.firstMatch
        let confirm = container.buttons["Archive"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "no Archive in the confirmation")
        confirm.click()
        let work = seed.sessions[1].id
        _ = try await daemon.poll("work archived", timeout: .seconds(10)) {
            try await self.daemon.withConnection { _, welcome in
                welcome.snapshot.sessions.first { $0.id == work }?.status == .archived ? true : nil
            }
        }
    }

    func testAClaudeAgentShowsNoBanner() async throws {
        _ = try await launchOnUnavailableCodex()
        selectHomeAgent()
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertTrue(field.isEnabled, "a Claude agent's composer is disabled")
        XCTAssertFalse(element("provider-unavailable-banner").exists, "a Claude agent shows the unavailable banner")
    }
}
