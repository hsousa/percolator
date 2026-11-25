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
        selectRootAgent(timeout: 20)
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

    /// #923: `/archive` archives the shown session at once when nothing runs in it (as the sidebar's does, #836), and is never
    /// sent as a prompt.
    func testArchiveArchivesTheSessionWithoutAskingAndIsNeverSentAsAPrompt() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()
        let row = element("session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.click()
        XCTAssertTrue(element("composer-field").waitForExistence(timeout: 10))

        submit("/archive")
        waitUntilGone("session-row-feature")
        XCTAssertFalse(app.sheets.firstMatch.exists || app.dialogs.firstMatch.exists, "the archive asked first")
        _ = try await daemon.poll("feature archived", timeout: .seconds(10)) {
            try await self.daemon.withConnection { _, welcome in
                welcome.snapshot.sessions.first { $0.id == seed.sessions[1].id }?.status == .archived ? true : nil
            }
        }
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

    /// A turn in main reports claude's command list (compact, context, review), which the daemon keeps on the project
    /// (#197). New Session's composer (#866) has no agent yet: it suggests the project's list. Esc closes its popover
    /// first, then the palette.
    func testNewSessionsComposerKnowsItsProjectsCommands() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openMain()
        submit("hello")
        XCTAssertTrue(reply().waitForExistence(timeout: 20))

        openNewSession()
        let field = newSessionField()
        field.click()
        field.typeText("/comp")
        XCTAssertTrue(element("slash-popover").waitForExistence(timeout: 10), "no slash popover in New Session")
        XCTAssertTrue(element("slash-command-compact").exists, "the project's /compact isn't suggested")
        field.typeKey(.escape, modifierFlags: [])
        waitUntilGone("slash-popover")
        XCTAssertTrue(newSessionPage().exists, "Esc closed the palette before the popover")
        field.typeKey(.escape, modifierFlags: [])
        waitUntilGone("palette-new-session")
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

    // MARK: Popover keys (#269)

    private func key(_ key: XCUIKeyboardKey, modifiers: XCUIElement.KeyModifierFlags = []) {
        element("composer-field").typeKey(key, modifierFlags: modifiers)
    }

    private func expectSelected(_ id: String, _ selected: Bool = true, file: StaticString = #filePath, line: UInt = #line) {
        let wait = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == %@", NSNumber(value: selected)), object: element(id))
        XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: 10), .completed, "\(id) isSelected never became \(selected)", file: file, line: line)
    }

    private func expectDraft(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let field = element("composer-field")
        let wait = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in (field.value as? String) == text }, object: field)
        XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: 10), .completed, "the draft is \"\(self.draft())\", not \"\(text)\"", file: file, line: line)
    }

    /// Runs a turn so claude's list (compact, context, review) is known.
    private func openAfterATurn() {
        openMain()
        submit("hello")
        XCTAssertTrue(reply().waitForExistence(timeout: 20))
    }

    func testArrowKeysMoveTheHighlightWrappingAndTheFooterFollowsIt() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openAfterATurn()

        typeInComposer("/c")
        XCTAssertTrue(element("slash-popover").waitForExistence(timeout: 10))
        for name in ["clear", "compact", "context"] {
            XCTAssertTrue(element("slash-command-\(name)").exists, "/\(name) is listed for /c")
        }
        // The first row starts highlighted and the footer describes it (a native command describes itself).
        expectSelected("slash-command-clear")
        expectText("slash-detail", contains: "Clear the conversation")

        key(.downArrow)
        expectSelected("slash-command-compact")
        expectSelected("slash-command-clear", false)
        // claude's /compact comes without a description here (the test daemon probes no catalog): no footer.
        waitUntilGone("slash-detail")

        key(.upArrow)
        expectSelected("slash-command-clear")
        // Wraps to the last row: /archive, matched on the `c` inside it, so after every prefix match.
        key(.upArrow)
        expectSelected("slash-command-archive")
        XCTAssertEqual(draft(), "/c", "moving the highlight never edits the draft")
    }

    func testTabCompletesEscDismissesUntilTheTextChangesAndShiftReturnAddsALine() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openAfterATurn()

        typeInComposer("/rev")
        XCTAssertTrue(element("slash-command-review").waitForExistence(timeout: 10))
        key(.tab)
        expectDraft("/review ")
        waitUntilGone("slash-popover")
        XCTAssertFalse(transcript().staticTexts["/review"].exists, "Tab only completes")

        element("composer-field").typeKey("a", modifierFlags: .command)
        key(.delete)
        typeInComposer("/co")
        XCTAssertTrue(element("slash-popover").waitForExistence(timeout: 10))
        key(.escape)
        waitUntilGone("slash-popover")
        XCTAssertEqual(draft(), "/co", "Esc leaves the draft alone")
        typeInComposer("m")
        XCTAssertTrue(element("slash-command-compact").waitForExistence(timeout: 10), "a changed text brings the popover back")

        // Shift-Return isn't the popover's: the field adds a line (no longer a lone /word, so the popover goes).
        key(.return, modifiers: .shift)
        waitUntilGone("slash-popover")
        XCTAssertTrue(draft().contains("\n"), "Shift-Return still adds a line")
        XCTAssertFalse(transcript().staticTexts["/com"].exists, "nothing was sent")
    }

    func testReturnRunsTheHighlightedBareCommand() async throws {
        try installRecordedFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openAfterATurn()

        typeInComposer("/clea")
        XCTAssertTrue(element("slash-command-clear").waitForExistence(timeout: 10))
        key(.return)
        XCTAssertTrue(element("agent-empty-state").waitForExistence(timeout: 20), "Return ran /clear")
        XCTAssertFalse(reply().exists)
        waitUntilDraftNoLonger(containing: "/clea")
    }

    func testReturnOnlyCompletesACommandTakingAnArgumentThenSendsAsUsual() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openAfterATurn()

        typeInComposer("/mod")
        XCTAssertTrue(element("slash-command-model").waitForExistence(timeout: 10))
        // The footer's label is the description (its value, the hint, isn't read: XCUI reads a group's value as "").
        expectText("slash-detail", contains: "Choose the model")
        key(.return)
        expectDraft("/model ")
        waitUntilGone("slash-popover")
        // Completing ran nothing (no double submit): no choices, nothing in the transcript.
        XCTAssertFalse(element("composer-choices").exists)
        XCTAssertFalse(transcript().staticTexts["/model"].exists)

        // The popover is gone, so Return is the field's again: a bare /model offers its choices.
        key(.return)
        XCTAssertTrue(element("composer-choices").waitForExistence(timeout: 10))
    }

    // MARK: A command anywhere in the prompt (#269)

    func testTabCompletesACommandMidPromptAndASlashInsideAWordShowsNoPopover() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openAfterATurn()

        typeInComposer("run /co")
        XCTAssertTrue(element("slash-command-compact").waitForExistence(timeout: 10), "a /word after other text opens the popover")
        key(.tab)
        expectDraft("run /compact ")
        waitUntilGone("slash-popover")

        element("composer-field").typeKey("a", modifierFlags: .command)
        key(.delete)
        typeInComposer("see a/b")
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(element("slash-popover").exists, "a slash inside a word is no command")
    }

    func testReturnMidPromptOnlyCompletesAndSendsNothing() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openAfterATurn()
        let prompts = transcript().staticTexts.matching(NSPredicate(format: "value BEGINSWITH 'run'"))

        typeInComposer("run /rev")
        XCTAssertTrue(element("slash-command-review").waitForExistence(timeout: 10))
        key(.return)
        expectDraft("run /review ")
        waitUntilGone("slash-popover")
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(prompts.count, 0, "Return mid-prompt sent nothing")
        XCTAssertFalse(element("composer-interrupt").exists, "no turn started")
    }

    func testThePopoverFollowsTheCaretIntoATokenAndEscLastsUntilTheTextChanges() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openAfterATurn()

        typeInComposer("x /co y")
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(element("slash-popover").exists, "the caret after `y` is in no command")
        // Two steps left: the caret sits right after `/co`.
        key(.leftArrow)
        key(.leftArrow)
        XCTAssertTrue(element("slash-command-compact").waitForExistence(timeout: 10), "the popover follows the caret into /co")
        key(.tab)
        expectDraft("x /compact y")
        waitUntilGone("slash-popover")
        // The caret is after the name and its space: typing (no click, which would move the caret) lands before `y`.
        element("composer-field").typeText("Z")
        expectDraft("x /compact Zy")

        element("composer-field").typeKey("a", modifierFlags: .command)
        key(.delete)
        typeInComposer("go /co")
        XCTAssertTrue(element("slash-popover").waitForExistence(timeout: 10))
        key(.escape)
        waitUntilGone("slash-popover")
        XCTAssertEqual(draft(), "go /co", "Esc leaves the draft alone")
        element("composer-field").typeText("n")
        XCTAssertTrue(element("slash-command-context").waitForExistence(timeout: 10), "a changed text brings the popover back")
    }

    /// Waits until `element`'s frame stays the same across half a second (an animation moving it has ended).
    private func waitUntilStill(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date.now.addingTimeInterval(10)
        var last = element.frame
        while Date.now < deadline {
            Thread.sleep(forTimeInterval: 0.5)
            let now = element.frame
            if now == last { return }
            last = now
        }
        XCTFail("\(element) never settled", file: file, line: line)
    }

    /// The popover floats over the transcript: showing it moves and resizes nothing in the composer, and it sits above the
    /// field with its leading edge by the field's.
    func testThePopoverFloatsAboveTheComposerWithoutMovingIt() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openAfterATurn()

        let composer = element("composer")
        let field = element("composer-field")
        let statusBar = element("status-bar")
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        XCTAssertTrue(statusBar.waitForExistence(timeout: 10))
        field.click()
        waitUntilStill(composer)
        let before = (composer: composer.frame, field: field.frame, status: statusBar.frame)

        field.typeText("/c")
        let popover = element("slash-popover")
        XCTAssertTrue(popover.waitForExistence(timeout: 10))
        waitUntilStill(popover)
        XCTAssertEqual(composer.frame, before.composer, "the popover never resizes or moves the composer")
        XCTAssertEqual(field.frame.minY, before.field.minY, "the field stays put")
        XCTAssertEqual(field.frame.height, before.field.height)
        XCTAssertEqual(statusBar.frame, before.status, "the status bar below stays put")

        let shown = popover.frame
        XCTAssertLessThanOrEqual(shown.maxY, field.frame.minY, "the popover's bottom is above the field")
        XCTAssertLessThanOrEqual(shown.maxY, composer.frame.minY, "it floats clear of the capsule")
        // Its rows' text lines up with the field's text, so its own edge sits just left of the field's (~10pt).
        XCTAssertEqual(shown.minX, field.frame.minX, accuracy: 16, "its leading edge is by the field's")
        XCTAssertGreaterThan(shown.height, 0)
    }

    /// The popover follows the token's `/` (#280): mid-line it moves right by about the text before the token, still above
    /// the field, within the capsule's trailing edge and without moving the composer; a prompt that starts with the
    /// token keeps it at the field's edge.
    func testThePopoverFollowsTheTokensSlashAcrossTheLine() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openAfterATurn()

        let composer = element("composer")
        let field = element("composer-field")
        let popover = element("slash-popover")
        field.click()
        waitUntilStill(composer)
        let before = (composer: composer.frame, field: field.frame)

        field.typeText("/c")
        XCTAssertTrue(popover.waitForExistence(timeout: 10))
        waitUntilStill(popover)
        let atStart = popover.frame
        XCTAssertEqual(atStart.minX, field.frame.minX, accuracy: 16, "a leading token: by the field's edge")

        field.typeKey("a", modifierFlags: .command)
        key(.delete)
        waitUntilGone("slash-popover")
        field.typeText("run the long command /c")
        XCTAssertTrue(popover.waitForExistence(timeout: 10))
        waitUntilStill(popover)
        let midLine = popover.frame
        XCTAssertGreaterThan(midLine.minX, atStart.minX + 60, "the popover moved right with the token's `/`")
        XCTAssertLessThanOrEqual(midLine.maxX, composer.frame.maxX + 1, "it stays within the capsule's trailing edge")
        XCTAssertGreaterThanOrEqual(midLine.minX, composer.frame.minX - 1)
        XCTAssertLessThanOrEqual(midLine.maxY, field.frame.minY, "still above the field")
        XCTAssertEqual(composer.frame, before.composer, "following the token never moves the composer")
        XCTAssertEqual(field.frame.minY, before.field.minY)
        XCTAssertEqual(field.frame.height, before.field.height)
    }

    /// Hover moving the highlight is checked by hand: XCUI's synthesized pointer moves reach SwiftUI's hover only
    /// sometimes on the VM lane.
    func testAClickOnARowThatIsNotHighlightedRunsIt() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openAfterATurn()

        typeInComposer("/c")
        let compact = element("slash-command-compact")
        XCTAssertTrue(compact.waitForExistence(timeout: 10))
        expectSelected("slash-command-clear")
        // Typing `/` then `c` shrinks the list: the popover's height animates, so its rows move until it settles.
        waitUntilStill(compact)
        // A person's pointer reaches the row before the click; if hover highlights it, a row without a description
        // empties the footer, whose room must stay so the row doesn't move out from under the pointer (#269: the
        // placeholder was shorter, the popover shrank, and the click landed on the row above).
        let before = compact.frame
        compact.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(compact.frame, before, "the row moved under the pointer")
        // /compact takes no argument: the click completes and sends it (claude lists it, so it is a prompt).
        compact.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(transcript().staticTexts["/compact"].waitForExistence(timeout: 20), "the click sent /compact")
        waitUntilGone("slash-popover")
        XCTAssertFalse(element("agent-empty-state").exists, "the highlighted /clear didn't run")
    }

    /// Completing from the popover puts the caret after the completed command (#130: the field's bound selection would keep
    /// it mid-word), so typing goes on at the end. Tab only completes (a click or Return would also run /compact, #269).
    func testACompletionLeavesTheCaretAtTheEnd() async throws {
        try installControlFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openMain()
        submit("hello")
        XCTAssertTrue(reply().waitForExistence(timeout: 20))

        typeInComposer("/comp")
        XCTAssertTrue(element("slash-command-compact").waitForExistence(timeout: 10))
        key(.tab)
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
