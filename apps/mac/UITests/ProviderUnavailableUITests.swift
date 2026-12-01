import PercolatorProtocol
import XCTest

/// An agent whose provider can't run on the host (#235, #457): the composer is disabled, the banner says why and offers
/// Check Again, Open Settings, Switch (an agent with no conversation) or New Session… (a started one) and Archive. The
/// harness's real Codex is unavailable (`TestDaemon.codexOff`: its binary doesn't exist), so a session edited to run
/// Codex while the daemon is down (`setProvider`) is that agent.
final class ProviderUnavailableUITests: PercolatorUITestCase {
    /// Seeds "demo" with a second session "work" run by the unavailable Codex (`started`: with a conversation already),
    /// launches, and selects it.
    private func launchOnUnavailableCodex(started: Bool = false) async throws -> TestDaemon.Seed {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "work"])
        daemon.kill()
        try setProvider("codex", of: seed.sessions[1], in: seed.project, conversationID: started ? "c0ffee00-0000-4000-8000-000000000001" : nil)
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

    /// A started conversation can't move: New Session… is offered instead of Switch.
    func testNewSessionOpensOnTheSameProjectWithNoPriorPrompt() async throws {
        _ = try await launchOnUnavailableCodex(started: true)
        XCTAssertTrue(element("provider-unavailable-banner").waitForExistence(timeout: 10), "no unavailable-provider banner")
        XCTAssertFalse(element("provider-unavailable-switch").exists, "a started conversation offers Switch")
        let newSession = element("provider-unavailable-new-session")
        XCTAssertTrue(newSession.waitForExistence(timeout: 10), "no New Session… on the banner")
        openNewSession { newSession.click() }
        // Nothing was ever sent on the Codex agent: the prompt opens empty.
        XCTAssertEqual(newSessionField().value as? String ?? "", "")
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("palette-new-session")
    }

    /// Nothing runs in the session (#836): archived at once, no confirmation.
    func testArchiveArchivesAnIdleSessionWithoutAsking() async throws {
        let seed = try await launchOnUnavailableCodex()
        let archive = element("provider-unavailable-archive")
        XCTAssertTrue(archive.waitForExistence(timeout: 10), "no Archive on the banner")
        archive.click()
        let work = seed.sessions[1].id
        _ = try await daemon.poll("work archived", timeout: .seconds(10)) {
            try await self.daemon.withConnection { _, welcome in
                welcome.snapshot.sessions.first { $0.id == work }?.status == .archived ? true : nil
            }
        }
    }

    /// Check Again asks the daemon to re-check; Codex still can't run, so the banner stays and says so.
    func testCheckAgainSaysTheProviderIsStillUnavailable() async throws {
        _ = try await launchOnUnavailableCodex()
        let check = element("provider-unavailable-check-again")
        XCTAssertTrue(check.waitForExistence(timeout: 10), "no Check Again on the banner")
        check.click()
        let result = element("provider-unavailable-result")
        XCTAssertTrue(result.waitForExistence(timeout: 20), "Check Again showed no result")
        let text = result.label + " " + (result.value as? String ?? "")
        XCTAssertTrue(text.contains("Still unavailable"), "unexpected Check Again result: \(text)")
        XCTAssertTrue(element("provider-unavailable-banner").exists, "the banner went for a provider that still can't run")
    }

    /// Open Settings shows Settings > Agents with Codex's status.
    func testOpenSettingsShowsTheAgentsPaneWithTheProvider() async throws {
        _ = try await launchOnUnavailableCodex()
        let open = element("provider-unavailable-open-settings")
        XCTAssertTrue(open.waitForExistence(timeout: 10), "no Open Settings on the banner")
        open.click()
        XCTAssertTrue(element("agents-pane").waitForExistence(timeout: 10), "Settings didn't open on Agents")
        let status = element("agents-status-codex")
        XCTAssertTrue(status.waitForExistence(timeout: 10), "the Agents pane has no Codex status")
        XCTAssertTrue(element("agents-binary-path-codex").exists, "the Agents pane has no Codex binary path field")
        // The last section of a lazy form: scrolled to before it exists.
        let lastRow = element("agents-max-live-children")
        for _ in 0..<10 where !lastRow.exists {
            element("agents-pane").scroll(byDeltaX: 0, deltaY: -400)
        }
        XCTAssertTrue(lastRow.waitForExistence(timeout: 5), "the Agents pane has no live sessions limit row")
    }

    /// An agent that never sent anything switches to Claude in place: the banner goes and the daemon stores the switch.
    func testSwitchMovesAnUnstartedAgentToClaude() async throws {
        let seed = try await launchOnUnavailableCodex()
        let switchButton = element("provider-unavailable-switch")
        XCTAssertTrue(switchButton.waitForExistence(timeout: 10), "no Switch on the banner")
        XCTAssertFalse(element("provider-unavailable-new-session").exists, "New Session… shown beside Switch")
        switchButton.click()
        waitUntilGone("provider-unavailable-banner")
        XCTAssertTrue(element("composer-field").isEnabled, "the composer stayed disabled after the switch")
        let work = seed.sessions[1].id
        _ = try await daemon.poll("work on Claude", timeout: .seconds(10)) {
            try await self.daemon.withConnection { _, welcome in
                welcome.snapshot.sessions.first { $0.id == work }?.agents.first?.resolvedProvider == .claude ? true : nil
            }
        }
    }

    func testAClaudeAgentShowsNoBanner() async throws {
        _ = try await launchOnUnavailableCodex()
        selectRootAgent()
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertTrue(field.isEnabled, "a Claude agent's composer is disabled")
        XCTAssertFalse(element("provider-unavailable-banner").exists, "a Claude agent shows the unavailable banner")
    }
}
