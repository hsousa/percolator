import XCTest

/// Slash commands in the composer (#122): `/clear`, `/model`, `/effort`, `/permissions`, an unknown command, `/terminal` and the
/// popover, over the recorded text turn (`installRecordedFakeClaude`), the control-answering fake (`installControlFakeClaude`,
/// for the status bar's catalog; it replays the turn for every prompt) and a turn that never ends. The recorded turn's `init`
/// lists `compact`, `context` and `review`, so once a turn has run claude's command list is known (to that agent, and to
/// its project's other sessions, #197). Text lookups are scoped to the transcript (a whole-app `staticTexts` query is slow).
final class SlashCommandsUITests: PercolatorUITestCase {
    private static let fixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "packages/PercolatorCore/Tests/PercolatorCoreTests/Fixtures/claude/text-turn.jsonl")

    /// The recorded turn without its `result` line, so the turn never ends: the agent stays busy and `/clear` is refused.
    private func installUnfinishedTurnFakeClaude() throws {
        var lines = try String(contentsOf: Self.fixture, encoding: .utf8).split(separator: "\n").map(String.init)
        lines.removeLast()
        let turn = daemon.home.appending(path: "unfinished-turn.jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: turn, atomically: true, encoding: .utf8)
        let script = daemon.home.appending(path: "fake-claude-unfinished")
        try "#!/bin/zsh -f\n\(Self.awaitPrompt)\ncat \(turn.path)\nwhile IFS= read -r input; do :; done\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try writeConfig(binary: script)
    }

    private func openMain() {
        launchApp()
        selectHomeAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        XCTAssertTrue(element("composer-field").waitForExistence(timeout: 10))
    }

    private func transcript() -> XCUIElement { app.scrollViews["transcript"].firstMatch }

    private func typeInComposer(_ text: String) {
        let field = element("composer-field")
        field.click()
        field.typeText(text)
    }

    /// Types `text` into the composer and sends it with the button, once the button is enabled: it stays disabled while the
    /// previous command's pick or clear is still in flight (and while the field is empty), so a command typed too early
    /// can't be dropped.
    private func submit(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        typeInComposer(text)
        let send = element("composer-send")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: send)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 20), .completed, "send never enabled for \(text)", file: file, line: line)
        send.click()
    }

    /// Waits until the composer's field no longer holds `text`: a native command that succeeded clears the draft.
    private func waitUntilDraftNoLonger(containing text: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line) {
        let field = element("composer-field")
        let cleared = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in !((field.value as? String) ?? "").contains(text) }, object: field)
        XCTAssertEqual(XCTWaiter().wait(for: [cleared], timeout: timeout), .completed, "the draft still holds \(text)", file: file, line: line)
    }

    private func draft() -> String { element("composer-field").value as? String ?? "" }

    private func reply() -> XCUIElement {
        transcript().staticTexts.matching(NSPredicate(format: "value CONTAINS 'Hello from Claude'")).firstMatch
    }

    private func expectText(_ id: String, contains text: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line) {
        let shown = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@ OR title CONTAINS %@", text, text, text)
        let wait = XCTNSPredicateExpectation(predicate: shown, object: element(id))
        XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: timeout), .completed, "\(id) never showed \(text)", file: file, line: line)
    }

    func testClearEmptiesTheTranscriptAndTheNextPromptStartsFresh() async throws {
        try installRecordedFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openMain()
        submit("hello")
        XCTAssertTrue(reply().waitForExistence(timeout: 20))

        submit("/clear")
        XCTAssertTrue(element("agent-empty-state").waitForExistence(timeout: 20))
        XCTAssertFalse(transcript().staticTexts["hello"].exists)
        XCTAssertFalse(reply().exists)
        // An empty field shows its placeholder as its value, so the draft is checked for the command, not for "".
        waitUntilDraftNoLonger(containing: "/clear")
        XCTAssertFalse(draft().contains("/clear"), "the draft clears once /clear succeeds")

        submit("again")
        XCTAssertTrue(transcript().staticTexts["again"].waitForExistence(timeout: 20))
        XCTAssertTrue(reply().waitForExistence(timeout: 20))
    }

    func testAClearRefusedWhileATurnRunsShowsTheErrorAndKeepsTheDraft() async throws {
        try installUnfinishedTurnFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openMain()
        submit("start")
        // The turn never ends: Interrupt replaces Send, so the command is sent with return.
        XCTAssertTrue(element("composer-interrupt").waitForExistence(timeout: 20))
        typeInComposer("/clear")
        element("composer-field").typeKey(.return, modifierFlags: [])
        XCTAssertTrue(element("composer-clear-error").waitForExistence(timeout: 10))
        XCTAssertTrue(draft().contains("/clear"), "a refused /clear keeps the draft")
        XCTAssertTrue(transcript().staticTexts["start"].exists, "the conversation is untouched")
    }

    func testModelPicksThroughTheStatusBarAndABadArgumentKeepsTheDraft() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openMain()
        submit("hello")
        XCTAssertTrue(reply().waitForExistence(timeout: 20))
        expectText("status-model", contains: "Sonnet")

        submit("/model opus")
        expectText("status-model", contains: "Opus")
        waitUntilDraftNoLonger(containing: "/model")
        XCTAssertFalse(transcript().staticTexts["/model opus"].exists, "a native command is never sent as a prompt")

        // `submit` waits for the send button, so this runs only once the previous command has settled.
        submit("/model nope")
        XCTAssertTrue(element("composer-slash-error").waitForExistence(timeout: 10))
        XCTAssertTrue(draft().contains("/model nope"), "a bad argument keeps the draft")
        expectText("status-model", contains: "Opus")
        typeInComposer("x")
        waitUntilGone("composer-slash-error")
    }

    func testEffortAndPermissionsPickThroughTheStatusBar() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openMain()
        submit("hello")
        XCTAssertTrue(reply().waitForExistence(timeout: 20))

        submit("/effort low")
        expectText("status-effort", contains: "Low")
        waitUntilDraftNoLonger(containing: "/effort")

        submit("/permissions plan")
        expectText("status-mode", contains: "Plan")
        waitUntilDraftNoLonger(containing: "/permissions")
        XCTAssertFalse(transcript().staticTexts["/effort low"].exists, "a native command is never sent as a prompt")
        XCTAssertFalse(transcript().staticTexts["/permissions plan"].exists, "a native command is never sent as a prompt")

        submit("/effort nope")
        XCTAssertTrue(element("composer-slash-error").waitForExistence(timeout: 10))
        XCTAssertTrue(draft().contains("/effort nope"), "a bad argument keeps the draft")
        expectText("status-effort", contains: "Low")
    }

    func testABareModelOffersChoicesThatApply() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openMain()
        submit("hello")
        XCTAssertTrue(reply().waitForExistence(timeout: 20))

        submit("/model")
        XCTAssertTrue(element("composer-choices").waitForExistence(timeout: 10))
        element("composer-choice-opus").click()
        expectText("status-model", contains: "Opus")
        waitUntilGone("composer-choices")
    }

    func testAnUnknownCommandShowsTheNoticeAndIsStillSent() async throws {
        // After a turn claude's command list is known (compact, context, review), so `/nonsense` is not one of them.
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openMain()
        submit("hello")
        XCTAssertTrue(reply().waitForExistence(timeout: 20))

        submit("/nonsense hi")
        XCTAssertTrue(element("composer-unknown-command").waitForExistence(timeout: 10))
        XCTAssertTrue(element("composer-open-terminal").exists)
        XCTAssertTrue(transcript().staticTexts["/nonsense hi"].waitForExistence(timeout: 20), "the text is sent as a prompt")
        typeInComposer("x")
        waitUntilGone("composer-unknown-command")
    }

    func testAFreshSessionKnowsItsProjectsCommands() async throws {
        // A turn in main reports claude's command list (compact, context, review), which the daemon keeps on the project
        // (#197). A new session's agent has listed nothing yet, so its composer falls back to the project's list: `/nonsense`
        // as its very first message already gets the notice (the test daemon runs no catalog probe, so no host list).
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openMain()
        submit("hello")
        XCTAssertTrue(reply().waitForExistence(timeout: 20))

        newSessionButton().click()
        let name = element("new-session-name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.click()
        name.typeText("fresh")
        element("new-session-create").click()
        XCTAssertTrue(element("session-row-fresh").waitForExistence(timeout: 20))
        waitForWindowTitle("fresh")
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        XCTAssertTrue(element("composer-field").waitForExistence(timeout: 10))

        submit("/nonsense")
        XCTAssertTrue(element("composer-unknown-command").waitForExistence(timeout: 10))
        XCTAssertTrue(element("composer-open-terminal").exists)
        XCTAssertTrue(transcript().staticTexts["/nonsense"].waitForExistence(timeout: 20), "the text is sent as a prompt")
        typeInComposer("x")
        waitUntilGone("composer-unknown-command")
    }

    func testTheUnknownCommandNoticeOffersToOpenTheTerminal() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openMain()
        submit("hello")
        XCTAssertTrue(reply().waitForExistence(timeout: 20))

        submit("/nonsense")
        XCTAssertTrue(element("composer-unknown-command").waitForExistence(timeout: 10))
        // The control fake answers every prompt, so the turn the notice's message started ends: no hand-off confirmation.
        waitUntilGone("composer-interrupt", timeout: 20)
        element("composer-open-terminal").click()
        XCTAssertTrue(element("handoff-banner").waitForExistence(timeout: 20))
        XCTAssertTrue(element("terminal-surface").waitForExistence(timeout: 30))
    }

    func testTerminalHandsTheConversationOff() async throws {
        try installRecordedFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openMain()
        submit("hello")
        XCTAssertTrue(reply().waitForExistence(timeout: 20))

        submit("/terminal")
        XCTAssertTrue(element("handoff-banner").waitForExistence(timeout: 20))
        XCTAssertTrue(element("terminal-surface").waitForExistence(timeout: 30))
        XCTAssertFalse(element("composer-field").isEnabled)
    }

    func testThePopoverMarksTheComposersOwnCommandsBuiltIn() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openMain()
        submit("hello")
        XCTAssertTrue(reply().waitForExistence(timeout: 20))

        typeInComposer("/c")
        XCTAssertTrue(element("slash-command-clear").waitForExistence(timeout: 10))
        XCTAssertEqual(element("slash-command-clear").value as? String, "builtIn", "the composer's own /clear is marked Built in")
        XCTAssertTrue(element("slash-command-compact").exists, "claude's /compact is listed")
        XCTAssertEqual(element("slash-command-compact").value as? String, "claude", "claude's command isn't marked")
    }

    /// Completing from the popover puts the caret after the completed command (#130: the field's bound selection would keep
    /// it mid-word), so typing goes on at the end.
    func testACompletionLeavesTheCaretAtTheEnd() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openMain()
        submit("hello")
        XCTAssertTrue(reply().waitForExistence(timeout: 20))

        typeInComposer("/comp")
        XCTAssertTrue(element("slash-command-compact").waitForExistence(timeout: 10))
        element("slash-command-compact").click()
        let field = element("composer-field")
        let completed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "/compact "), object: field)
        XCTAssertEqual(XCTWaiter().wait(for: [completed], timeout: 10), .completed, "composer: \(draft())")
        // Keystrokes sent to the app (not clicked into the field, which would move the caret) land at the end.
        app.typeText("now")
        let typed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value ENDSWITH %@", "now"), object: field)
        XCTAssertEqual(XCTWaiter().wait(for: [typed], timeout: 10), .completed, "composer: \(draft())")
        XCTAssertEqual(draft(), "/compact now")
    }
}
