import XCTest

/// Queued messages (#148): a message sent while a turn runs waits at the end of the transcript as a queued row (caption
/// `queued-caption-<row id>`, its text in `value`, toolbar always shown) with Edit, Cancel and Send now. The fake `claude` keeps its first turn
/// running until the daemon interrupts it (then ends it with an interrupted result); every later prompt gets a quick
/// successful turn (`Queued reply <n>.`). Row ids are daemon-made, so elements are matched by id prefix; text lookups are
/// scoped to the transcript.
final class QueuedMessagesUITests: PercolatorUITestCase {
    /// The recorded text turn without its `result` line, so the first turn stays running; an `interrupt` control request
    /// ends it with an interrupted result, and any other non-control line (a prompt) is answered with a finished turn.
    private func installQueueFakeClaude() throws {
        var lines = try String(contentsOf: Self.textTurnFixture, encoding: .utf8).split(separator: "\n").map(String.init)
        lines.removeLast()
        let turn = daemon.home.appending(path: "busy-turn.jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: turn, atomically: true, encoding: .utf8)
        let interrupted = #"{"type":"result","subtype":"error_during_execution","is_error":true,"duration_ms":5,"total_cost_usd":0}"#
        let finished = #"{"type":"result","subtype":"success","is_error":false,"result":"done","duration_ms":1,"total_cost_usd":0}"#
        let script = daemon.home.appending(path: "fake-claude-queue")
        try #"""
        #!/bin/zsh -f
        \#(Self.awaitPrompt)
        cat \#(turn.path)
        busy=1
        n=1
        while IFS= read -r input; do
          if [[ $input == *'"subtype":"interrupt"'* ]]; then
            if (( busy )); then
              busy=0
              print -r -- '\#(interrupted)'
            fi
          elif [[ $input == *'"type":"control_request"'* ]]; then
            :
          else
            n=$(( n + 1 ))
            print -r -- "{\"type\":\"assistant\",\"message\":{\"id\":\"msg_q$n\",\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"Queued reply $n.\"}]},\"parent_tool_use_id\":null}"
            print -r -- '\#(finished)'
          fi
        done

        """#.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try writeConfig(binary: script)
    }

    private func transcript() -> XCUIElement { app.scrollViews["transcript"].firstMatch }

    private func draft() -> String { element("composer-field").value as? String ?? "" }

    private func inTranscript(prefix: String) -> XCUIElement {
        transcript().descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }

    private func caption() -> XCUIElement { inTranscript(prefix: "queued-caption-") }

    /// The caption reads `text`. A plain `Text` exposes its string as the static text's value (its label stays empty), so
    /// both are accepted, as elsewhere in these tests.
    private func waitForCaption(_ text: String) -> Bool {
        wait(caption(), "label == %@ OR value == %@", text, text)
    }

    private func captionText() -> String { "label: '\(caption().label)', value: '\(caption().value as? String ?? "")'" }

    private func action(_ id: String) -> XCUIElement { inTranscript(prefix: "message-action-\(id)-queued-") }

    private func wait(_ element: XCUIElement, _ format: String, _ args: Any..., timeout: TimeInterval = 20) -> Bool {
        let predicate = NSPredicate(format: format, argumentArray: args)
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    /// The composer no longer holds `text` (an empty field's value may read as its placeholder, so emptiness isn't compared).
    private func waitForDraft(withoutText text: String) -> Bool {
        let field = element("composer-field")
        let cleared = NSPredicate { _, _ in !((field.value as? String) ?? "").contains(text) }
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: cleared, object: field)], timeout: 20) == .completed
    }

    /// Opens `main`, sends `first` (a turn that stays running), then queues `second` while it runs, with Return or by
    /// clicking the Send button beside Interrupt. Checks that Send shows beside Interrupt once there is text.
    private func queueSecondWhileBusy(viaSendButton: Bool = false, file: StaticString = #filePath, line: UInt = #line) async throws {
        try installQueueFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHomeAgent()
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10), file: file, line: line)
        field.click()
        field.typeText("first")
        element("composer-send").click()
        XCTAssertTrue(element("composer-interrupt").waitForExistence(timeout: 20), "the first turn never started", file: file, line: line)
        XCTAssertTrue(waitForDraft(withoutText: "first"), "the composer kept the first prompt", file: file, line: line)

        field.click()
        field.typeText("second")
        XCTAssertTrue(element("composer-send").waitForExistence(timeout: 5), "no Send beside Interrupt while busy", file: file, line: line)
        XCTAssertTrue(element("composer-interrupt").exists, file: file, line: line)
        if viaSendButton {
            element("composer-send").click()
        } else {
            field.typeKey(.return, modifierFlags: [])
        }
        XCTAssertTrue(caption().waitForExistence(timeout: 20), "the queued row never showed", file: file, line: line)
        XCTAssertTrue(waitForDraft(withoutText: "second"), "the composer kept the queued text", file: file, line: line)
    }

    func testQueueWhileBusyShowsQueuedRow() async throws {
        try await queueSecondWhileBusy(viaSendButton: true)
        XCTAssertTrue(waitForCaption("Queued"), "caption: \(captionText())")
        XCTAssertTrue(transcript().staticTexts["second"].firstMatch.exists)
        // A queued row's toolbar shows without hover.
        for id in ["edit", "cancel", "send-now"] {
            XCTAssertTrue(wait(action(id), "exists == true AND hittable == true", timeout: 10), "\(id) isn't shown")
        }
        XCTAssertTrue(action("edit").isEnabled, "Edit is disabled on an empty composer")
    }

    func testCancelRemovesQueuedRow() async throws {
        try await queueSecondWhileBusy()
        XCTAssertTrue(wait(action("cancel"), "hittable == true", timeout: 10))
        action("cancel").click()
        XCTAssertTrue(wait(caption(), "exists == false"), "the queued row is still there")
        XCTAssertFalse(transcript().staticTexts["second"].firstMatch.exists)
        // The running turn is untouched.
        XCTAssertTrue(element("composer-interrupt").exists)
    }

    /// Edit is offered only on an empty composer (the cells refresh as the composer fills and empties), fills it with the
    /// queued text and focuses it, so typing goes on after the taken text.
    func testEditFollowsTheComposerFillsItAndFocusesIt() async throws {
        try await queueSecondWhileBusy()
        XCTAssertTrue(wait(action("edit"), "hittable == true AND isEnabled == true", timeout: 10))
        let field = element("composer-field")
        field.click()
        field.typeText("draft")
        XCTAssertTrue(wait(action("edit"), "isEnabled == false", timeout: 10), "Edit is enabled while the composer holds text")
        field.typeKey("a", modifierFlags: .command)
        field.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(waitForDraft(withoutText: "draft"), "the composer kept the draft")
        XCTAssertTrue(wait(action("edit"), "isEnabled == true", timeout: 10), "Edit stays disabled once the composer is empty")

        action("edit").click()
        XCTAssertTrue(wait(field, "value == %@", "second"), "composer: \(draft())")
        XCTAssertTrue(wait(caption(), "exists == false"), "the queued row is still there")
        // Focused: keystrokes sent to the app (not to the field) land after the taken text.
        // The caret is at the end of the restored text (#130: the field's bound selection would keep the old caret).
        app.typeText(" more")
        XCTAssertTrue(wait(field, "value ENDSWITH %@", " more"), "typing didn't land at the end: \(draft())")
        XCTAssertTrue(wait(field, "value == %@", "second more"), "the composer wasn't focused: \(draft())")
    }

    func testSendNowInterruptsAndSends() async throws {
        try await queueSecondWhileBusy()
        XCTAssertTrue(wait(action("send-now"), "hittable == true", timeout: 10))
        action("send-now").click()
        XCTAssertTrue(wait(caption(), "exists == false"), "the queued row is still there")
        // `second` is now a prompt row, answered by its own turn.
        XCTAssertTrue(transcript().staticTexts["second"].firstMatch.waitForExistence(timeout: 20))
        let reply = transcript().staticTexts.matching(NSPredicate(format: "value CONTAINS 'Queued reply'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 20), "the sent-now prompt got no reply")
        XCTAssertTrue(wait(element("composer-interrupt"), "exists == false"), "the turn never ended")
    }

    func testInterruptPausesQueue() async throws {
        try await queueSecondWhileBusy()
        app.typeKey(".", modifierFlags: .command)
        XCTAssertTrue(waitForCaption("Queued · paused"), "caption: \(captionText())")
        XCTAssertTrue(wait(element("composer-interrupt"), "exists == false"), "the turn never ended")
        // Paused: nothing was dispatched.
        XCTAssertFalse(transcript().staticTexts.matching(NSPredicate(format: "value CONTAINS 'Queued reply'")).firstMatch.exists)
    }
}
