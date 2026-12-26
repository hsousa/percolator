import AppKit
import PercolatorClient
import PercolatorProtocol
import XCTest

final class AgentSurfaceUITests: PercolatorUITestCase {
    /// The recorded text turn with `bulk` assistant messages of ~1 MB thinking each inserted before its result line:
    /// far over the daemon's 4 MiB snapshot budget. Generated here; the recorded fixture is never edited.
    private static func longTurn(bulk: Int = 6) throws -> String {
        var lines = try String(contentsOf: textTurnFixture, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        let result = lines.removeLast()
        let filler = String(repeating: "x", count: 1_000_000)
        for index in 0 ..< bulk {
            lines.append(#"{"type":"assistant","message":{"id":"msg_bulk_\#(index)","role":"assistant","content":[{"type":"thinking","thinking":"\#(filler)"}]},"parent_tool_use_id":null}"#)
        }
        lines.append(result)
        return lines.joined(separator: "\n") + "\n"
    }

    func testALongSessionLoadsEarlierPagesAfterOnePress() async throws {
        try installFakeClaude(turn: try Self.longTurn())
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let agent = seed.sessions[0].agents[0].id
        // The turn runs before the app connects, so the app's subscribe gets a snapshot cut to the daemon's budget.
        let (client, _) = try await daemon.connect()
        let (_, events) = try await client.subscribe(agent: agent)
        try await client.prompt("hello", to: agent)
        for await streamed in events {
            if case .turnCompleted = streamed.event { break }
        }
        await client.close()

        launchApp()
        selectRootAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        let loadEarlier = element("load-earlier")
        XCTAssertTrue(loadEarlier.waitForExistence(timeout: 20))
        // #1610: the snapshot starts inside the turn, past its prompt; the prompt and its fold show before any page loads.
        XCTAssertTrue(app.staticTexts["hello"].waitForExistence(timeout: 20), app.debugDescription)
        let fold = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'turn-fold-'")).firstMatch
        XCTAssertTrue(fold.waitForExistence(timeout: 20), app.debugDescription)
        // The newest window (one ~1 MB thought, folded) fits the view: nothing to scroll, so Load earlier is pressed once.
        // #1531: each page landing with the view still at the top loads the next by itself (each cut to the budget), no
        // further click, until the daemon has nothing older (the button goes away).
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: loadEarlier)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 20), .completed)
        loadEarlier.click()
        XCTAssertTrue(loadEarlier.waitForNonExistence(timeout: 60))
        // Whole, this turn hides nothing but thoughts without a call, which have no row: no fold, its prompt and answer.
        XCTAssertTrue(app.staticTexts["hello"].exists && app.staticTexts["Hello from Claude."].exists, app.debugDescription)
    }

    func testSendingAPromptShowsTheAgentsReply() async throws {
        try installFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("hello")
        element("composer-send").click()
        // The prompt echoes into the transcript and the recorded reply streams in.
        XCTAssertTrue(app.staticTexts["hello"].waitForExistence(timeout: 20))
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "value CONTAINS 'Hello from Claude'")).firstMatch.waitForExistence(timeout: 20)
        )
    }

    /// ↑ on an empty composer recalls the last sent prompt, ↓ past it brings the empty draft back (#613).
    func testArrowsRecallTheSentPrompt() async throws {
        try installFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("hello")
        element("composer-send").click()
        XCTAssertTrue(app.staticTexts["hello"].waitForExistence(timeout: 20))
        XCTAssertTrue(waitForValue(field, "", timeout: 10), "the send emptied the composer")
        field.typeKey(.upArrow, modifierFlags: [])
        XCTAssertTrue(waitForValue(field, "hello", timeout: 10), "↑ recalls the sent prompt")
        field.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(waitForValue(field, "", timeout: 10), "↓ past the newest restores the draft")
    }

    /// The transcript runs behind the glass composer (#1105): its scroll view reaches below the field's top, while the
    /// newest row, at the bottom, rests above the bubble.
    func testTheTranscriptScrollsBehindTheComposer() async throws {
        try installFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("hello")
        element("composer-send").click()
        let transcript = app.scrollViews["transcript"].firstMatch
        let reply = transcript.staticTexts.matching(NSPredicate(format: "value CONTAINS 'Hello from Claude'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 20))
        XCTAssertGreaterThan(transcript.frame.maxY, field.frame.minY, "the transcript reaches under the composer")
        XCTAssertLessThan(reply.frame.maxY, field.frame.minY, "the newest row sits above the bubble")
    }

    /// A streaming reply goes through our own renderer (#553): half-written bold shows as bold text, not raw markers,
    /// and the row ends on the final text.
    func testAStreamingReplyShowsHalfWrittenMarkdownAndEndsOnTheFinalText() async throws {
        try installStreamingMarkdownFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("hello")
        element("composer-send").click()
        let transcript = app.scrollViews["transcript"].firstMatch
        let streaming = transcript.staticTexts.matching(NSPredicate(format: "value == 'Streaming Bold'")).firstMatch
        XCTAssertTrue(streaming.waitForExistence(timeout: 20))
        XCTAssertFalse(transcript.staticTexts.matching(NSPredicate(format: "value CONTAINS '**'")).firstMatch.exists)

        FileManager.default.createFile(atPath: streamReleaseMarker.path, contents: nil)
        let final = transcript.staticTexts.matching(NSPredicate(format: "value == 'Streaming Bold text done.'")).firstMatch
        XCTAssertTrue(final.waitForExistence(timeout: 20))
        XCTAssertFalse(transcript.staticTexts.matching(NSPredicate(format: "value CONTAINS '**'")).firstMatch.exists)
    }

    /// Clicking empty space in a transcript row, or between rows, leaves the cursor in the composer (#106).
    func testClickingTheTranscriptKeepsTheComposerFocused() async throws {
        try installFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("hello")
        element("composer-send").click()
        let transcript = app.scrollViews["transcript"].firstMatch
        let prompt = transcript.staticTexts["hello"].firstMatch
        let reply = transcript.staticTexts.matching(NSPredicate(format: "value CONTAINS 'Hello from Claude'")).firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 20))
        XCTAssertTrue(reply.waitForExistence(timeout: 20))

        field.click()
        field.typeText("q")
        let origin = transcript.coordinate(withNormalizedOffset: .zero)
        let right = transcript.frame.width - 24
        // Empty space to the right of the prompt row's content, then of the reply row's, then in the gap between the two rows.
        for y in [prompt.frame.midY, reply.frame.midY, (prompt.frame.maxY + reply.frame.minY) / 2] {
            origin.withOffset(CGVector(dx: right, dy: y - transcript.frame.minY)).click()
        }
        app.typeText("z")
        let typed = field.value as? String ?? ""
        XCTAssertTrue(typed.contains("z") && typed.contains("q"), "typing after clicking the transcript did not reach the composer; value: \(typed)")
    }

    /// A click in the sidebar, on a row or on its empty space, leaves the cursor in the composer; rows still select.
    func testClickingTheSidebarKeepsTheComposerFocused() async throws {
        try installFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "other"])
        launchApp()
        selectRootAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("a")
        let sidebar = app.outlines["sidebar"].firstMatch
        XCTAssertTrue(sidebar.waitForExistence(timeout: 10))

        sidebar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).click()
        app.typeText("b")
        element("session-row-demo").click()
        app.typeText("c")
        XCTAssertEqual(field.value as? String, "abc", "typing after clicking the sidebar did not reach the composer")

        element("session-row-other").click()
        waitForWindowTitle("other")
        element("session-row-demo").click()
        waitForRootTitle("demo")
        app.typeText("d")
        XCTAssertEqual(field.value as? String, "abcd")
    }

    /// Clicking the reply's text never takes focus from the composer (drawn rows take focus only for a selection, #740);
    /// typing then goes to the composer, after its draft (#600).
    func testTypingAfterClickingTranscriptTextGoesToTheComposer() async throws {
        let (_, _, reply) = try await sendHelloAndWait()
        let field = element("composer-field")
        field.click()
        field.typeText("draft ")
        reply.click()
        XCTAssertTrue(field.value(forKey: "hasKeyboardFocus") as? Bool ?? false, "clicking the reply's text took the composer's focus")
        app.typeText("hi")
        XCTAssertTrue(field.value(forKey: "hasKeyboardFocus") as? Bool ?? false, "typing didn't focus the composer")
        XCTAssertEqual(field.value as? String, "draft hi")
    }

    /// A tool row opened by the person stays open when it scrolls out of the table's reach and back (#106): its state lives in
    /// `TranscriptRowState`, not in the recycled cell.
    func testAnExpandedToolRowStaysExpandedAfterScrollingAwayAndBack() async throws {
        try installToolFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("run it")
        element("composer-send").click()
        let transcript = app.scrollViews["transcript"].firstMatch
        let end = transcript.staticTexts["THE-END-MARKER"].firstMatch
        XCTAssertTrue(end.waitForExistence(timeout: 30), "the turn never finished")
        openTurnFolds(in: transcript)
        let tool = transcript.descendants(matching: .any).matching(identifier: "tool-line-toolu_bash").firstMatch
        func frameInView(_ matches: (any XCUIElementSnapshot) -> Bool) -> CGRect? { self.frameInView(of: transcript, matches) }
        let isTool: (any XCUIElementSnapshot) -> Bool = { $0.identifier == "tool-line-toolu_bash" }
        let isEnd = Self.isEndMarker
        func isVisible(_ matches: (any XCUIElementSnapshot) -> Bool) -> Bool { frameInView(matches) != nil }

        // Which way is the top? From the bottom, scrolling toward it moves the end marker down (or out of view).
        scrollToEndMarker(in: transcript)
        let before = try XCTUnwrap(frameInView(isEnd), "the end marker isn't in view at the bottom").minY
        scroll(transcript, by: 600)
        let up: CGFloat = (frameInView(isEnd).map { $0.minY > before + 1 } ?? true) ? 1 : -1
        for _ in 0 ..< 30 where !isVisible(isTool) { scroll(transcript, by: up * 600) }
        XCTAssertTrue(isVisible(isTool), "the tool row never came into view")
        expectState(tool, value: "Collapsed")
        XCTAssertTrue(settled(transcript), "the transcript left the accessibility tree")
        tool.click()
        expectState(tool, value: "Expanded")

        // Away: back to the bottom, far enough that the row is outside the table's live rows (or at least the viewport).
        for _ in 0 ..< 30 where isVisible(isTool) { scroll(transcript, by: -up * 1200) }
        XCTAssertFalse(isVisible(isTool), "the tool row never left the viewport")
        for _ in 0 ..< 30 where !isVisible(isTool) { scroll(transcript, by: up * 600) }
        XCTAssertTrue(isVisible(isTool), "the tool row never came back into view")
        expectState(tool, value: "Expanded", "the row's expansion was lost when it scrolled away and back")
    }

    func testAFreshAgentInvitesTheFirstPromptAndGoesAwayOnceSent() async throws {
        try installFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        XCTAssertTrue(element("agent-empty-state").waitForExistence(timeout: 10))
        // Reached from another session, the agent surface appears with its empty state already shown, so nothing has to
        // move the cursor into the composer: click it first.
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        app.typeText("hello")
        XCTAssertEqual(field.value as? String, "hello")
        element("composer-send").click()
        XCTAssertTrue(app.staticTexts["hello"].waitForExistence(timeout: 20))
        XCTAssertFalse(element("agent-empty-state").exists)
    }

    func testAnUnsentPromptSurvivesSwitchingSessions() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "other"])
        launchApp()
        selectRootAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("half typed")
        element("session-row-other").click()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertNotEqual(field.value as? String, "half typed")
        selectRootAgent()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, "half typed")
    }

    // MARK: Message toolbar (#145)

    func testHoveringAReplyShowsItsToolbarAndCopyCopiesIt() async throws {
        // A 4 s flash (1.5 s in the app): XCUITest's idle wait after a click can outlast 1.5 s and miss it.
        let (transcript, _, reply) = try await sendHelloAndWait(extraArguments: ["-PercolatorMessageConfirmationSeconds", "4"])
        let strip = try toolbar(under: reply, in: transcript)
        let copy = copyButton(in: strip)
        XCTAssertTrue(waitForToolbar(strip, shown: false), "the toolbar shows before any hover")
        reply.hover()
        XCTAssertTrue(waitForToolbar(strip, shown: true), "hovering the reply didn't show its toolbar")
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        copy.click()
        XCTAssertTrue(waitForValue(copy, "Copied"), "Copy didn't confirm after the click")
        // Cleared: an empty value may read as "" or nil, so wait for it to stop being "Copied".
        let cleared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != 'Copied'"), object: copy)
        XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 10), .completed, "the Copy confirmation never cleared")
        // The composer keeps the cursor after clicking a toolbar button.
        app.typeText("z")
        XCTAssertTrue((element("composer-field").value as? String ?? "").contains("z"), "the Copy click took focus from the composer")
        // Away from the row (onto the composer): the toolbar hides again.
        element("composer-field").hover()
        XCTAssertTrue(waitForToolbar(strip, shown: false), "the toolbar stayed after the pointer left")
        assertClipboardPastes("Hello from Claude.")
    }

    /// The toolbar's trailing label says when a message was sent: "This minute" for the prompt just typed, and the recorded
    /// `timestamp` (an old date) for the replayed reply; both carry the full date as the accessibility value.
    func testHoveringShowsWhenTheMessageWasSent() async throws {
        let (transcript, prompt, reply) = try await sendHelloAndWait()
        let promptStrip = try toolbar(under: prompt, in: transcript)
        let promptTime = timestamp(in: promptStrip)
        XCTAssertTrue(waitForToolbar(promptStrip, shown: false), "the toolbar shows before any hover")
        XCTAssertFalse(promptTime.exists && promptTime.isHittable, "the time shows before any hover")
        prompt.hover()
        XCTAssertTrue(promptTime.waitForExistence(timeout: 5))
        // The system's relative style rounds: under 30 s "This minute", then "1 minute ago" on a slow run.
        XCTAssertTrue(["This minute", "1 minute ago"].contains(promptTime.label), "prompt time reads \(promptTime.label)")
        XCTAssertFalse((promptTime.value as? String ?? "").isEmpty, "no full date on the prompt's time")
        let replyStrip = try toolbar(under: reply, in: transcript)
        reply.hover()
        let replyTime = timestamp(in: replyStrip)
        XCTAssertTrue(replyTime.waitForExistence(timeout: 5), "the reply has no time (the recorded line's timestamp)")
        XCTAssertFalse((replyTime.value as? String ?? "").isEmpty)
    }

    func testCopyOnAPromptCopiesItsText() async throws {
        let (transcript, prompt, _) = try await sendHelloAndWait()
        let strip = try toolbar(under: prompt, in: transcript)
        prompt.hover()
        XCTAssertTrue(waitForToolbar(strip, shown: true))
        copyButton(in: strip).click()
        assertClipboardPastes("hello")
    }

    // MARK: Prompt bubbles (#201)

    private func promptElements(_ prefix: String, in transcript: XCUIElement) -> XCUIElement {
        transcript.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }

    /// The frame of the first element `matches` picks in one snapshot of the transcript, or nil when it isn't in view (#203):
    /// `exists` then `frame` resolves queries more than once, and reading a `frame` doesn't wait (actions and
    /// `waitForExistence` do), so mid-scroll on a busy machine it could miss even the scroll view. A row missing from the
    /// snapshot is just not shown: no failure, no retries (an element's own `snapshot()` retries and collects debug
    /// information for a missing row, which once crashed the runner).
    private func frameInView(of transcript: XCUIElement, _ matches: (any XCUIElementSnapshot) -> Bool) -> CGRect? {
        guard let (frame, viewport) = frameInSnapshot(of: transcript, matches) else { return nil }
        let overlap = frame.intersection(viewport)
        return overlap.isNull || overlap.height <= 0 ? nil : frame
    }

    /// The frame of the first element `matches` picks in one snapshot of the transcript, in view or not (a row the table
    /// still hosts), with the transcript's own frame.
    private func frameInSnapshot(
        of transcript: XCUIElement, _ matches: (any XCUIElementSnapshot) -> Bool
    ) -> (frame: CGRect, viewport: CGRect)? {
        guard settled(transcript), let tree = (try? transcript.snapshot()) ?? (try? transcript.snapshot()) else { return nil }
        func find(_ node: any XCUIElementSnapshot) -> (any XCUIElementSnapshot)? {
            if matches(node) { return node }
            for child in node.children { if let found = find(child) { return found } }
            return nil
        }
        guard let frame = find(tree)?.frame else { return nil }
        return (frame, tree.frame)
    }

    private static let isEndMarker: (any XCUIElementSnapshot) -> Bool = {
        $0.elementType == .staticText && ($0.label == "THE-END-MARKER" || $0.value as? String == "THE-END-MARKER")
    }

    /// Brings the end marker back into view after a turn fold opened (#1508): the click unpins the transcript (#913) and
    /// the opened rows push the end below the viewport. The wheel's direction isn't known yet (it follows the system's
    /// natural-scrolling setting), so one way, then the other: the wrong one stops at the top.
    private func scrollToEndMarker(in transcript: XCUIElement) {
        for sign: CGFloat in [-1, 1] {
            for _ in 0 ..< 10 where frameInView(of: transcript, Self.isEndMarker) == nil { scroll(transcript, by: sign * 1200) }
        }
    }

    /// A long prompt shows clamped with a Show more toggle; opening it grows the bubble, and the expansion survives the
    /// row scrolling out of the table's reach and back (its state lives in `TranscriptRowState`, not the recycled cell).
    func testALongPromptClampsAndItsExpansionSurvivesScrolling() async throws {
        try installToolFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        // Return sends, so the multi-line prompt goes in through the pasteboard.
        let longPrompt = (1...80).map { "Prompt line \($0)" }.joined(separator: "\n") + "\nPROMPT-END-MARKER"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(longPrompt, forType: .string)
        field.click()
        field.typeKey("v", modifierFlags: .command)
        element("composer-send").click()
        let transcript = app.scrollViews["transcript"].firstMatch
        XCTAssertTrue(transcript.staticTexts["THE-END-MARKER"].firstMatch.waitForExistence(timeout: 30), "the turn never finished")
        // Closed, the turn shows only the prompt, its fold and the end marker (#1508): open it, so the 40 paragraphs of the
        // answer lie between the prompt and the end and the prompt can scroll out of view.
        openTurnFolds(in: transcript)
        let toggle = promptElements("prompt-show-more-", in: transcript)
        // Visibility and frames come from one snapshot per check (`frameInView(of:_:)`, #203), never `exists` + `frame`.
        func frameInView(_ matches: (any XCUIElementSnapshot) -> Bool) -> CGRect? { self.frameInView(of: transcript, matches) }
        let isToggle: (any XCUIElementSnapshot) -> Bool = { $0.identifier.hasPrefix("prompt-show-more-") }
        let isBubble: (any XCUIElementSnapshot) -> Bool = { $0.identifier.hasPrefix("prompt-bubble-") }
        let isEnd = Self.isEndMarker
        func isVisible(_ matches: (any XCUIElementSnapshot) -> Bool) -> Bool { frameInView(matches) != nil }
        // Which way is the top? From the bottom, scrolling toward it moves the end marker down (or out of view).
        scrollToEndMarker(in: transcript)
        let before = try XCTUnwrap(frameInView(isEnd), "the end marker isn't in view at the bottom").minY
        scroll(transcript, by: 600)
        let up: CGFloat = (frameInView(isEnd).map { $0.minY > before + 1 } ?? true) ? 1 : -1
        for _ in 0 ..< 40 where !isVisible(isToggle) { scroll(transcript, by: up * 600) }
        XCTAssertTrue(isVisible(isToggle), "the prompt's Show more never came into view")
        expectState(toggle, value: "Collapsed", label: "Show more")
        // Where the toggle sits under the bubble's top, and the bubble's own height: the clamped text's accessibility
        // frame is what is drawn, never the clipped text below it. Expanded, the toggle sits below the viewport, so these
        // read the snapshot whether or not the element shows.
        func frames() throws -> (toggle: CGRect, bubble: CGRect) {
            (try XCTUnwrap(frameInSnapshot(of: transcript, isToggle)?.frame, "the toggle isn't in the transcript"),
             try XCTUnwrap(frameInSnapshot(of: transcript, isBubble)?.frame, "the bubble isn't in the transcript"))
        }
        func toggleOffset() throws -> CGFloat { let current = try frames(); return current.toggle.minY - current.bubble.minY }
        let clampedOffset = try toggleOffset()
        let clampedHeight = try frames().bubble.height
        XCTAssertGreaterThan(clampedOffset, 0)
        XCTAssertLessThanOrEqual(clampedOffset, 260, "the collapsed prompt isn't clamped")
        XCTAssertLessThan(clampedHeight, 300, "the collapsed bubble's frame spans its clipped text")
        attach(transcript, "prompt-collapsed")
        XCTAssertTrue(settled(transcript), "the transcript left the accessibility tree")
        toggle.click()
        expectState(toggle, value: "Expanded", label: "Show less")
        XCTAssertGreaterThan(try toggleOffset(), 2 * clampedOffset, "expanding didn't show more of the prompt")
        XCTAssertGreaterThan(try frames().bubble.height, 2 * clampedHeight, "the expanded bubble isn't taller")
        attach(transcript, "prompt-expanded")

        // Away: toward the bottom until the end marker shows and the prompt is gone, then back up to its toggle.
        func promptGone() -> Bool { isVisible(isEnd) && !isVisible(isBubble) }
        for _ in 0 ..< 60 where !promptGone() { scroll(transcript, by: -up * 600) }
        XCTAssertTrue(promptGone(), "the prompt never left the viewport")
        for _ in 0 ..< 60 where !isVisible(isToggle) { scroll(transcript, by: up * 600) }
        XCTAssertTrue(isVisible(isToggle), "the prompt never came back into view")
        expectState(toggle, value: "Expanded", "the prompt's expansion was lost when it scrolled away and back")
        XCTAssertTrue(settled(transcript), "the transcript left the accessibility tree")
        toggle.click()
        expectState(toggle, value: "Collapsed", label: "Show more")
    }

    /// Waits for the transcript before an action resolves it (#279): an action or `screenshot()` resolves its query once,
    /// with no wait, and while the table re-lays out (a scroll, an expansion) on a busy runner the scroll view can be
    /// briefly missing from the accessibility tree ("No matches found for ScrollView 'transcript'").
    /// `exists` first: `waitForExistence` costs about a second even when the element is there.
    private func settled(_ transcript: XCUIElement) -> Bool { transcript.exists || transcript.waitForExistence(timeout: 10) }

    /// A toggle's value (and label) once they read so (#279): right after an expand/collapse the table re-lays out and
    /// the transcript can be missing from the accessibility tree, so a direct `value`/`label` read (one query, no wait)
    /// fails with "No matches found for ScrollView 'transcript'". The predicate polls through that.
    private func expectState(
        _ element: XCUIElement, value: String, label: String? = nil, _ message: String = "", line: UInt = #line
    ) {
        let predicate = label.map { NSPredicate(format: "value == %@ AND label == %@", value, $0) } ?? NSPredicate(format: "value == %@", value)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 10)
        XCTAssertEqual(result, .completed, "expected value \(value)\(label.map { ", label \($0)" } ?? ""). \(message)", line: line)
    }

    /// Scrolls the transcript once it resolves.
    private func scroll(_ transcript: XCUIElement, by deltaY: CGFloat) {
        XCTAssertTrue(settled(transcript), "the transcript left the accessibility tree")
        transcript.scroll(byDeltaX: 0, deltaY: deltaY)
    }

    private func attach(_ element: XCUIElement, _ name: String) {
        guard settled(element) else { return }
        let attachment = XCTAttachment(screenshot: element.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// A short prompt is a right-aligned bubble with no Show more; its hover toolbar sits under the bubble's trailing
    /// edge, while a reply's toolbar sits at the reply's leading edge.
    func testAPromptsBubbleAndToolbarSitOnTheTrailingSide() async throws {
        let (transcript, prompt, reply) = try await sendHelloAndWait()
        let bubble = promptElements("prompt-bubble-", in: transcript)
        XCTAssertTrue(bubble.waitForExistence(timeout: 10), "the prompt has no bubble")
        XCTAssertFalse(promptElements("prompt-show-more-", in: transcript).exists, "a short prompt shows Show more")
        let edge = transcript.frame.width * 0.1
        XCTAssertGreaterThan(bubble.frame.maxX, transcript.frame.maxX - edge, "the bubble isn't against the trailing side: \(bubble.frame)")
        XCTAssertGreaterThan(bubble.frame.minX, reply.frame.minX + transcript.frame.width * 0.1, "the bubble isn't right of the reply: \(bubble.frame) vs \(reply.frame)")

        let promptStrip = try toolbar(under: prompt, in: transcript)
        prompt.hover()
        XCTAssertTrue(waitForToolbar(promptStrip, shown: true), "hovering the prompt didn't show its toolbar")
        // The toolbar is buttons then the time, trailing-aligned: the time is its trailing-most item.
        let time = timestamp(in: promptStrip)
        XCTAssertTrue(time.waitForExistence(timeout: 5), "the prompt's toolbar has no time")
        XCTAssertEqual(time.frame.maxX, bubble.frame.maxX, accuracy: 20, "the prompt's toolbar isn't at the bubble's trailing edge")
        XCTAssertLessThan(copyButton(in: promptStrip).frame.maxX, time.frame.minX + 1, "Copy isn't before the time")

        let replyStrip = try toolbar(under: reply, in: transcript)
        reply.hover()
        XCTAssertTrue(waitForToolbar(replyStrip, shown: true), "hovering the reply didn't show its toolbar")
        XCTAssertEqual(copyButton(in: replyStrip).frame.minX, reply.frame.minX, accuracy: 30, "the reply's toolbar isn't at the reply's leading edge")
    }

    /// With keyboard navigation on, ⌃⇧⇥ from the composer (its ⇧⇥ cycles the permission mode, #1072) walks back into the
    /// transcript; focusing a toolbar button shows the toolbar and Space runs it (#200).
    func testKeyboardNavigationReachesTheToolbar() async throws {
        let (transcript, _, reply) = try await sendHelloAndWait(extraArguments: ["-AppleKeyboardUIMode", "2"])
        let strip = try toolbar(under: reply, in: transcript)
        XCTAssertTrue(waitForToolbar(strip, shown: false))
        element("composer-field").click()
        var shown = false
        for _ in 0 ..< 12 {
            app.typeKey(.tab, modifierFlags: [.control, .shift])
            if waitForToolbar(strip, shown: true, timeout: 3) { shown = true; break }
        }
        guard shown else { return XCTFail("⌃⇧⇥ from the composer never reached the reply's toolbar") }
        // Entered from below at its last button: ⇧⇥ walks back to Copy.
        let copy = copyButton(in: strip)
        func copyFocused() -> Bool {
            let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: copy)
            return XCTWaiter.wait(for: [focused], timeout: 2) == .completed
        }
        var onCopy = copyFocused()
        for _ in 0 ..< 6 where !onCopy {
            app.typeKey(.tab, modifierFlags: .shift)
            onCopy = copyFocused()
        }
        XCTAssertTrue(onCopy, "⇧⇥ never focused the reply's Copy")
        app.typeKey(.space, modifierFlags: [])
        assertClipboardPastes("Hello from Claude.")
    }

    /// In a wide pane the conversation is a centered column capped at `ContentWidth.conversation` (#236): the composer,
    /// the reply and the prompt bubble stay inside it while the agent surface fills the pane.
    func testTheConversationIsACenteredColumnInAWideWindow() async throws {
        // A column narrower than any screen's pane, set by the Debug-only launch override of `ContentWidth.conversation`.
        let column: CGFloat = 480
        let (transcript, _, reply) = try await sendHelloAndWait(extraArguments: ["-PercolatorContentWidth", "\(Int(column))"])
        let surface = element("agent-surface")
        XCTAssertTrue(surface.waitForExistence(timeout: 10))
        let pane = surface.frame
        XCTAssertGreaterThan(pane.width, column + 40, "the window is too narrow to show a cap (agent surface \(pane.width) pt)")
        let columnMinX = pane.midX - column / 2
        let columnMaxX = pane.midX + column / 2

        let composer = element("composer")
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        let box = composer.frame
        XCTAssertLessThanOrEqual(box.width, column + 1, "the composer isn't capped at the column")
        XCTAssertEqual(box.midX, pane.midX, accuracy: 2, "the composer isn't centered in the agent surface")

        // The transcript (and its scroll bar) still spans the pane; its text stays in the column.
        XCTAssertGreaterThan(transcript.frame.width, column + 20, "the transcript doesn't fill the pane")
        let text = reply.frame
        XCTAssertLessThanOrEqual(text.width, column + 1, "the reply is wider than the column")
        XCTAssertGreaterThanOrEqual(text.minX, columnMinX - 1, "the reply starts left of the column")
        XCTAssertLessThanOrEqual(text.maxX, columnMaxX + 1, "the reply ends right of the column")

        // The prompt bubble is right-aligned to the column, not to the pane.
        let bubble = transcript.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'prompt-bubble-'")).firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 10))
        XCTAssertLessThanOrEqual(bubble.frame.maxX, columnMaxX + 1, "the prompt bubble ends right of the column")
        XCTAssertGreaterThan(bubble.frame.maxX, columnMaxX - 60, "the prompt bubble isn't at the column's trailing edge")
    }
}
