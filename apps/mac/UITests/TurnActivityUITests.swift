import XCTest

/// The live activity row (#579, #654): while a turn runs, the transcript ends with `turn-activity` (rising bubbles + a
/// word, read as plain "Working…"), the pinned transcript keeps it in view under a reply longer than the pane, and it goes when the turn ends.
/// The fake `claude` answers the first prompt with the recorded text turn plus a long reply and no `result`, so the turn
/// stays running until an `interrupt` control request ends it.
final class TurnActivityUITests: PercolatorUITestCase {
    private static let lastLine = "Line 80 of a long reply."

    private func installBusyFakeClaude() throws {
        var lines = try String(contentsOf: Self.textTurnFixture, encoding: .utf8).split(separator: "\n").map(String.init)
        lines.removeLast()
        // Taller than any window: the row is only in view if the transcript followed its end.
        let text = (1...80).map { "Line \($0) of a long reply." }.joined(separator: #"\n\n"#)
        lines.append(
            #"{"type":"assistant","message":{"id":"msg_long","role":"assistant","content":[{"type":"text","text":"\#(text)"}]},"parent_tool_use_id":null}"#
        )
        let turn = daemon.home.appending(path: "busy-long-turn.jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: turn, atomically: true, encoding: .utf8)
        let interrupted = #"{"type":"result","subtype":"error_during_execution","is_error":true,"duration_ms":5,"total_cost_usd":0}"#
        let script = daemon.home.appending(path: "fake-claude-activity")
        try #"""
        #!/bin/zsh -f
        \#(Self.awaitPrompt)
        cat \#(turn.path)
        busy=1
        while IFS= read -r input; do
          if [[ $input == *'"subtype":"interrupt"'* ]] && (( busy )); then
            busy=0
            print -r -- '\#(interrupted)'
          fi
        done

        """#.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try writeConfig(binary: script)
    }

    private func transcript() -> XCUIElement { app.scrollViews["transcript"].firstMatch }

    private func activity() -> XCUIElement {
        transcript().descendants(matching: .any).matching(identifier: "turn-activity").firstMatch
    }

    private func wait(_ element: XCUIElement, _ format: String, timeout: TimeInterval = 20) -> Bool {
        XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: element)], timeout: timeout) == .completed
    }

    func testARunningTurnEndsThePinnedTranscriptWithTheActivityRow() async throws {
        try installBusyFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent()
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertFalse(activity().exists, "an idle agent shows the activity row")
        field.click()
        field.typeText("first")
        element("composer-send").click()
        XCTAssertTrue(element("composer-interrupt").waitForExistence(timeout: 20), "the turn never started")

        // The whole long reply arrived and the transcript followed it: its last line and the row after it are in view.
        let last = transcript().staticTexts.matching(NSPredicate(format: "value CONTAINS %@", Self.lastLine)).firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 20), "the long reply never arrived")
        XCTAssertTrue(wait(activity(), "exists == true AND hittable == true"), "the activity row isn't in view at the transcript end")
        let row = activity().frame
        XCTAssertTrue(transcript().frame.contains(row), "the activity row \(row) is outside the transcript \(transcript().frame)")
        // A static-text element exposes its accessibility label as its value on macOS. The reply still streams (no
        // result), yet the row reads plain "Working…": never its changing word (#654).
        let spoken = activity().value as? String ?? ""
        XCTAssertEqual(spoken, "Working…", "label: '\(activity().label)'")
        XCTAssertFalse(element("jump-to-latest").exists, "the transcript stopped following its end")

        // The turn ends: the row goes, and the transcript still ends in view.
        app.typeKey(".", modifierFlags: .command)
        XCTAssertTrue(wait(element("composer-interrupt"), "exists == false"), "the turn never ended")
        XCTAssertTrue(wait(activity(), "exists == false"), "the activity row outlived its turn")
        XCTAssertFalse(element("jump-to-latest").exists, "the transcript lost its end when the row went")
    }

    /// Starts the busy turn from the field and waits for Interrupt.
    private func startBusyTurn() async throws -> XCUIElement {
        try installBusyFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent()
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("first")
        element("composer-send").click()
        XCTAssertTrue(element("composer-interrupt").waitForExistence(timeout: 20), "the turn never started")
        return field
    }

    /// Esc in the field interrupts a running turn, as the CLI's does; what was typed meanwhile stays.
    func testEscapeInTheFieldInterruptsTheTurn() async throws {
        let field = try await startBusyTurn()
        field.typeText("next")
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        XCTAssertTrue(wait(element("composer-interrupt"), "exists == false"), "Esc didn't interrupt the turn")
        XCTAssertEqual(field.value as? String, "next")
    }

    /// Esc with the transcript focused (outside the field) interrupts too.
    func testEscapeOutsideTheFieldInterruptsTheTurn() async throws {
        _ = try await startBusyTurn()
        // The long reply covers the whole transcript: click one of its lines.
        let line = transcript().staticTexts.matching(NSPredicate(format: "value CONTAINS %@", Self.lastLine)).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 20), "the long reply never arrived")
        line.click()
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        XCTAssertTrue(wait(element("composer-interrupt"), "exists == false"), "Esc didn't interrupt the turn")
    }
}
