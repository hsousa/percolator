import XCTest

/// Queued messages (#148): a message sent while a turn runs waits at the end of the transcript as a queued row (caption
/// `queued-caption-<row id>`, its text in `value`, toolbar always shown until it is delivered) with Edit, Cancel and Send now. The fake `claude` keeps its first turn
/// running until the daemon interrupts it (then ends it with an interrupted result); every later prompt gets a quick
/// successful turn (`Queued reply <n>.`). Row ids are daemon-made, so elements are matched by id prefix; text lookups are
/// scoped to the transcript.
final class QueuedMessagesUITests: PercolatorUITestCase {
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
        selectRootAgent()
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

    private func quickReply(_ number: Int) -> XCUIElement {
        transcript().staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "Quick reply \(number).")).firstMatch
    }

    /// #1512: a message sent while the turn runs goes into it (Delivered, with the agent's quick reply), Send's menu keeps
    /// one for after the turn, and Send now hands that one over too; the turn reads both and never stops.
    func testMessagesGoIntoTheRunningTurn() async throws {
        try installDeliveringFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent()
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("first")
        element("composer-send").click()
        XCTAssertTrue(element("composer-interrupt").waitForExistence(timeout: 20), "the first turn never started")
        XCTAssertTrue(waitForDraft(withoutText: "first"))

        field.click()
        field.typeText("second")
        field.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(caption().waitForExistence(timeout: 20), "the message never showed")
        XCTAssertTrue(waitForCaption("Delivered"), "caption: \(captionText())")
        XCTAssertTrue(quickReply(1).waitForExistence(timeout: 10), "no quick reply under the message")
        XCTAssertTrue(wait(action("interrupt-send"), "exists == false", timeout: 10), "a delivered message shows its toolbar without hover")
        caption().hover()
        XCTAssertTrue(wait(action("interrupt-send"), "hittable == true", timeout: 10), "hover shows no toolbar")
        XCTAssertFalse(action("send-now").exists, "a delivered message still offers Send now")

        field.click()
        field.typeText("third")
        element("composer-send").rightClick()
        let after = app.menuItems["Send after this turn"].firstMatch
        XCTAssertTrue(after.waitForExistence(timeout: 5), "Send's menu has no Send after this turn")
        after.click()
        XCTAssertTrue(wait(action("send-now"), "hittable == true", timeout: 20), "the third message isn't queued")
        XCTAssertFalse(quickReply(2).exists, "a queued message reached the agent")

        action("send-now").click()
        XCTAssertTrue(quickReply(2).waitForExistence(timeout: 20), "Send now didn't deliver")
        XCTAssertTrue(wait(caption(), "exists == false"), "a read message is still waiting: \(captionText())")
        for text in ["second", "third"] { XCTAssertTrue(transcript().staticTexts[text].firstMatch.exists, "\(text) left the transcript") }
        XCTAssertTrue(element("composer-interrupt").exists, "the turn was interrupted")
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
