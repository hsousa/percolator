import XCTest

/// Provider capability gating (#222) with a second provider (`extraProviders`: Claude-backed "Codex" that has no usage
/// windows, background tasks, slash commands, hand-off or live settings and its own modes and efforts). The same ids exist
/// for Claude. Both agents run the control-answering fake `claude`.
final class ProviderCapabilitiesUITests: PercolatorUITestCase {
    override func makeDaemon() throws -> TestDaemon { try TestDaemon(extraProviders: ["codex"]) }

    private func transcript() -> XCUIElement { app.scrollViews["transcript"].firstMatch }

    private func send(_ text: String) {
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText(text)
        let send = element("composer-send")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: send)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 20), .completed, "send never enabled")
        send.click()
    }

    private func waitForReply() {
        XCTAssertTrue(
            transcript().staticTexts.matching(NSPredicate(format: "value CONTAINS 'Hello from Claude'")).firstMatch.waitForExistence(timeout: 20),
            "the turn never ended")
    }

    private func openAddMenu() {
        let add = element("toolbar-add")
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.click()
        XCTAssertTrue(element("add-diff").waitForExistence(timeout: 5), "the Add menu didn't open")
    }

    func testACodexSessionHasItsOwnModesEffortsAndNoClaudeOnlyControls() async throws {
        // The recorded fake answers no `initialize`, so no Claude model catalog (with its own efforts) lands on Codex.
        try installRecordedFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try await daemon.createSession(in: seed.project, name: "cdx", provider: "codex")
        launchApp()
        let row = element("session-row-cdx")
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.click()
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))

        // The popover offers the composer's own commands (still marked Built in) but no /terminal: Codex has no hand-off.
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("/")
        XCTAssertTrue(element("slash-command-clear").waitForExistence(timeout: 10), "no slash popover for Codex")
        XCTAssertEqual(element("slash-command-clear").value as? String, "builtIn", "Codex's /clear isn't marked Built in")
        XCTAssertFalse(element("slash-command-terminal").exists, "/terminal is offered without hand-off")
        field.typeKey(.delete, modifierFlags: [])

        // `/terminal` is not Codex's command here: it is sent as a prompt, with no "open it in a terminal" notice and
        // no unknown-command note (Codex has no slash commands, so every `/word` is a prompt).
        send("/terminal")
        waitForReply()
        XCTAssertFalse(element("composer-open-terminal").exists, "/terminal was held back as an unknown command")
        XCTAssertFalse(element("composer-unknown-command").exists, "Codex's /terminal got the unknown-command note")

        XCTAssertTrue(element("status-bar").waitForExistence(timeout: 10))
        XCTAssertFalse(element("status-usage").exists, "a provider without usage windows shows the usage button")

        element("status-mode").click()
        for mode in ["read-only", "auto", "full-access"] {
            XCTAssertTrue(element("status-mode-\(mode)").waitForExistence(timeout: 5), "no mode \(mode)")
        }
        app.typeKey(.escape, modifierFlags: [])
        element("status-effort").click()
        for level in ["low", "high"] {
            XCTAssertTrue(element("status-effort-\(level)").waitForExistence(timeout: 5), "no effort \(level)")
        }
        XCTAssertFalse(element("status-effort-xhigh").exists, "Claude's xhigh effort is offered")
        app.typeKey(.escape, modifierFlags: [])

        openAddMenu()
        XCTAssertFalse(element("add-tasks").exists, "Background Tasks is offered without background tasks")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertFalse(element("tasks-chip").exists)
    }

    func testAClaudeSessionKeepsUsageAndTasks() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHomeAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        send("hello")
        waitForReply()
        XCTAssertTrue(element("status-usage").waitForExistence(timeout: 20), "Claude has no usage button")
        openAddMenu()
        XCTAssertTrue(element("add-tasks").waitForExistence(timeout: 5), "Claude has no Background Tasks item")
        app.typeKey(.escape, modifierFlags: [])
    }
}
