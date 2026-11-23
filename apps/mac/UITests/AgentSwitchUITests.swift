import PercolatorProtocol
import XCTest

/// One agent surface kept across session switches (ADR 0016, #794): what belongs to an agent stays with it when the
/// window shows another one and comes back (typed text, a notice, a provider banner's result), a prompt sent just before
/// a switch lands in its own agent, and keyboard focus follows the agent shown. Each click showing the clicked session's
/// transcript is `RowSwitchPerfUITests`' functional tests.
final class AgentSwitchUITests: PercolatorUITestCase {
    /// Launches on `names` (after the root session), with the recorded turn as every agent's `claude`.
    private func launch(_ names: [String]) async throws {
        try installRecordedFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"] + names)
        launchApp()
    }

    private func show(_ name: String) {
        let row = element("session-row-\(name)")
        XCTAssertTrue(row.waitForExistence(timeout: 20), "no row for \(name)")
        row.click()
        waitForWindowTitle(name)
        XCTAssertTrue(element("composer-field").waitForExistence(timeout: 10), "\(name) shows no composer")
    }

    private func draft() -> String { element("composer-field").value as? String ?? "" }

    private func expectDraft(_ text: String, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let field = element("composer-field")
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in (field.value as? String ?? "") == text }, object: field)
        XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 10), .completed, "\(message): the composer holds \"\(self.draft())\"", file: file, line: line)
    }

    private func transcriptText(_ text: String) -> XCUIElement {
        app.scrollViews["transcript"].firstMatch.staticTexts
            .matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
    }

    private func reply() -> XCUIElement { transcriptText("Hello from Claude") }

    func testTypedTextStaysWithItsAgent() async throws {
        try await launch(["one", "two"])
        show("one")
        let field = element("composer-field")
        field.click()
        field.typeText("draft of one")
        show("two")
        expectDraft("", "two shows one's text")
        element("composer-field").click()
        element("composer-field").typeText("draft of two")
        show("one")
        expectDraft("draft of one", "one lost its text")
        show("two")
        expectDraft("draft of two", "two lost its text")
    }

    /// A notice (here an unknown command's) is its agent's: gone while another agent shows, back with its agent.
    func testANoticeStaysWithItsAgent() async throws {
        try await launch(["one", "two"])
        show("one")
        // After a turn the agent's command list is known, so `/nonsense` is not one of them.
        sendPrompt("hello")
        XCTAssertTrue(reply().waitForExistence(timeout: 20), "one's turn never finished")
        sendPrompt("/nonsense hi")
        XCTAssertTrue(element("composer-unknown-command").waitForExistence(timeout: 10), "no notice on one")
        show("two")
        waitUntilGone("composer-unknown-command")
        show("one")
        XCTAssertTrue(element("composer-unknown-command").waitForExistence(timeout: 10), "one's notice didn't come back")
    }

    /// A prompt sent and followed at once by a switch is the first agent's: it shows in its transcript, never in the
    /// other's.
    func testAPromptSentJustBeforeASwitchLandsInItsAgent() async throws {
        try await launch(["one", "two"])
        show("two")
        show("one")
        let field = element("composer-field")
        field.click()
        field.typeText("prompt for one")
        element("composer-send").click()
        element("session-row-two").click()
        waitForWindowTitle("two")
        XCTAssertFalse(transcriptText("prompt for one").waitForExistence(timeout: 3), "one's prompt shows in two")
        expectDraft("", "two's composer took one's prompt")
        show("one")
        XCTAssertTrue(transcriptText("prompt for one").waitForExistence(timeout: 20), "one's prompt never landed in one")
    }

    /// Keys typed right after a switch go to the shown agent's composer: the focus restore runs per agent shown.
    func testFocusFollowsTheSwitch() async throws {
        try await launch(["one", "two"])
        show("one")
        element("composer-field").click()
        show("two")
        app.typeText("keys for two")
        expectDraft("keys for two", "the keys didn't reach two's composer")
        show("one")
        app.typeText("keys for one")
        expectDraft("keys for one", "the keys didn't reach one's composer")
        show("two")
        expectDraft("keys for two", "two's text changed")
    }

    /// A provider banner's Check Again result is its agent's: another unavailable agent's banner shows none.
    func testABannerResultDoesNotShowOnAnotherAgent() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "one", "two"])
        daemon.kill()
        for session in seed.sessions.dropFirst() { try setProvider("codex", of: session, in: seed.project) }
        try await daemon.start()
        launchApp()
        show("one")
        let check = element("provider-unavailable-check-again")
        XCTAssertTrue(check.waitForExistence(timeout: 10), "no Check Again on one's banner")
        check.click()
        XCTAssertTrue(element("provider-unavailable-result").waitForExistence(timeout: 20), "Check Again showed no result")
        show("two")
        XCTAssertTrue(element("provider-unavailable-banner").waitForExistence(timeout: 10), "two shows no banner")
        waitUntilGone("provider-unavailable-result")
    }
    /// One's transcript is a reply taller than the window: its first prompt is out of view at the bottom.
    private func installLongReplyFakeClaude() throws {
        var lines = try String(contentsOf: Self.textTurnFixture, encoding: .utf8).split(separator: "\n").map(String.init)
        let result = lines.removeLast()
        let text = (1...80).map { "Line \($0) of a long reply." }.joined(separator: #"\n\n"#)
        lines.append(
            #"{"type":"assistant","message":{"id":"msg_long","role":"assistant","content":[{"type":"text","text":"\#(text)"}]},"parent_tool_use_id":null}"#
        )
        lines.append(result)
        try installFakeClaude(turn: lines.joined(separator: "\n") + "\n")
    }

    /// The reading position is its agent's (#795): one read from its top shows its top again after two was shown, with
    /// Jump to latest offered; two, never scrolled, shows its bottom.
    func testTheReadingPositionStaysWithItsAgent() async throws {
        try installLongReplyFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "one", "two"])
        launchApp()
        show("one")
        sendPrompt("read me first")
        XCTAssertTrue(transcriptText("Line 80 of a long reply.").waitForExistence(timeout: 20), "one's reply never arrived")
        let transcript = app.scrollViews["transcript"].firstMatch
        let prompt = transcriptText("read me first")
        let inView = NSPredicate { _, _ in prompt.exists && prompt.isHittable && transcript.frame.intersects(prompt.frame) }
        let outOfView = NSPredicate { _, _ in !(prompt.exists && prompt.isHittable && transcript.frame.intersects(prompt.frame)) }
        func wait(_ predicate: NSPredicate, _ message: String) {
            let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
            XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 10), .completed, message)
        }
        wait(outOfView, "one doesn't show its bottom after the reply")
        transcript.scroll(byDeltaX: 0, deltaY: 20_000)
        wait(inView, "scrolling up didn't show one's prompt")
        XCTAssertTrue(element("jump-to-latest").waitForExistence(timeout: 10), "no Jump to latest after scrolling up")

        show("two")
        waitUntilGone("jump-to-latest")
        show("one")
        wait(inView, "one came back elsewhere than where it was read")
        XCTAssertTrue(element("jump-to-latest").waitForExistence(timeout: 10), "one came back without Jump to latest")
    }

    /// The pill (#850) reads "Latest" while nothing arrived since the person left the end, and goes once pressed.
    func testTheLatestPillIsOfferedFarFromTheEndAndGoesWhenPressed() async throws {
        try installLongReplyFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "one"])
        launchApp()
        show("one")
        sendPrompt("read me first")
        XCTAssertTrue(transcriptText("Line 80 of a long reply.").waitForExistence(timeout: 20), "the reply never arrived")
        app.scrollViews["transcript"].firstMatch.scroll(byDeltaX: 0, deltaY: 20_000)
        let pill = element("jump-to-latest")
        XCTAssertTrue(pill.waitForExistence(timeout: 10), "no pill far from the end")
        XCTAssertTrue(pill.label.hasPrefix("Latest"), "unexpected pill label: \(pill.label)")
        pill.click()
        waitUntilGone("jump-to-latest")
    }
}
