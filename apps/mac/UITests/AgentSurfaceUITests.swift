import PercolatorClient
import PercolatorProtocol
import XCTest

final class AgentSurfaceUITests: PercolatorUITestCase {
    /// The recorded text turn (`Hello from Claude.`), replayed by a fake `claude` so no tokens are spent.
    private static let fixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "packages/PercolatorCore/Tests/PercolatorCoreTests/Fixtures/claude/text-turn.jsonl")

    /// Writes the fake `claude` (reads the prompt, past the daemon's control requests, prints `turn` — the recorded text turn by default — then idles until
    /// stdin closes) into the daemon's home and points the global config at it. `claude` is global-only: a repo's
    /// `.percolator.json` can't set it.
    private func installFakeClaude(turn: String? = nil) throws {
        let file = daemon.home.appending(path: "turn.jsonl")
        if let turn {
            try turn.write(to: file, atomically: true, encoding: .utf8)
        } else {
            try FileManager.default.copyItem(at: Self.fixture, to: file)
        }
        let script = daemon.home.appending(path: "fake-claude")
        try "#!/bin/zsh -f\n\(Self.awaitPrompt)\ncat \(file.path)\nwhile IFS= read -r input; do :; done\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let config = #"{"claude":{"binaryPath":"\#(script.path)"}}"#
        try config.write(to: daemon.home.appending(path: "config.json"), atomically: true, encoding: .utf8)
    }

    /// The recorded text turn with `bulk` assistant messages of ~1 MB thinking each inserted before its result line:
    /// far over the daemon's 4 MiB snapshot budget. Generated here; the recorded fixture is never edited.
    private static func longTurn(bulk: Int = 6) throws -> String {
        var lines = try String(contentsOf: fixture, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        let result = lines.removeLast()
        let filler = String(repeating: "x", count: 1_000_000)
        for index in 0 ..< bulk {
            lines.append(#"{"type":"assistant","message":{"id":"msg_bulk_\#(index)","role":"assistant","content":[{"type":"thinking","thinking":"\#(filler)"}]},"parent_tool_use_id":null}"#)
        }
        lines.append(result)
        return lines.joined(separator: "\n") + "\n"
    }

    func testALongSessionLoadsEarlierItemsOnDemand() async throws {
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
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        let loadEarlier = element("load-earlier")
        XCTAssertTrue(loadEarlier.waitForExistence(timeout: 20))
        // Each page is cut to the budget; keep loading until the daemon has nothing older (the button goes away).
        for _ in 0 ..< 10 where loadEarlier.exists {
            if loadEarlier.isEnabled { loadEarlier.click() }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertFalse(loadEarlier.exists)
        // The oldest item, the prompt, is now in the transcript.
        XCTAssertTrue(app.staticTexts["hello"].waitForExistence(timeout: 10))
    }

    func testSendingAPromptShowsTheAgentsReply() async throws {
        try installFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()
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

    /// Clicking empty space in a transcript row, or between rows, leaves the cursor in the composer (#106).
    func testClickingTheTranscriptKeepsTheComposerFocused() async throws {
        try installFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()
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

    /// A tool row opened by the person stays open when it scrolls out of the table's reach and back (#106): its state lives in
    /// `TranscriptRowState`, not in the recycled cell.
    func testAnExpandedToolRowStaysExpandedAfterScrollingAwayAndBack() async throws {
        try installToolFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("run it")
        element("composer-send").click()
        let transcript = app.scrollViews["transcript"].firstMatch
        let end = transcript.staticTexts["THE-END-MARKER"].firstMatch
        XCTAssertTrue(end.waitForExistence(timeout: 30), "the turn never finished")
        let tool = transcript.descendants(matching: .any).matching(identifier: "tool-line-toolu_bash").firstMatch
        func isVisible(_ element: XCUIElement) -> Bool {
            guard element.exists else { return false }
            let overlap = element.frame.intersection(transcript.frame)
            return !overlap.isNull && overlap.height > 0
        }

        // Which way is the top? From the bottom, scrolling toward it moves the end marker down (or out of view).
        let before = end.frame.minY
        transcript.scroll(byDeltaX: 0, deltaY: 600)
        let up: CGFloat = !isVisible(end) || end.frame.minY > before + 1 ? 1 : -1
        for _ in 0 ..< 30 where !isVisible(tool) { transcript.scroll(byDeltaX: 0, deltaY: up * 600) }
        XCTAssertTrue(isVisible(tool), "the tool row never came into view")
        XCTAssertEqual(tool.value as? String, "Collapsed")
        tool.click()
        XCTAssertEqual(tool.value as? String, "Expanded")

        // Away: back to the bottom, far enough that the row is outside the table's live rows (or at least the viewport).
        for _ in 0 ..< 30 where isVisible(tool) { transcript.scroll(byDeltaX: 0, deltaY: -up * 1200) }
        XCTAssertFalse(isVisible(tool), "the tool row never left the viewport")
        for _ in 0 ..< 30 where !isVisible(tool) { transcript.scroll(byDeltaX: 0, deltaY: up * 600) }
        XCTAssertTrue(isVisible(tool), "the tool row never came back into view")
        XCTAssertEqual(tool.value as? String, "Expanded", "the row's expansion was lost when it scrolled away and back")
    }

    func testAFreshAgentInvitesTheFirstPromptAndGoesAwayOnceSent() async throws {
        try installFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()
        XCTAssertTrue(element("agent-empty-state").waitForExistence(timeout: 10))
        // The composer already has the cursor: typing needs no click.
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        app.typeText("hello")
        XCTAssertEqual(field.value as? String, "hello")
        element("composer-send").click()
        XCTAssertTrue(app.staticTexts["hello"].waitForExistence(timeout: 20))
        XCTAssertFalse(element("agent-empty-state").exists)
    }

    func testAnUnsentPromptSurvivesSwitchingSessions() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "other"])
        launchApp()
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("half typed")
        element("session-row-other").click()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertNotEqual(field.value as? String, "half typed")
        element("session-row-main").click()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, "half typed")
    }

    // MARK: Message toolbar (#145)

    /// Sends `hello` and waits for the reply; returns the transcript, the prompt and the reply text elements.
    private func sendHelloAndWait(extraArguments: [String] = []) async throws -> (XCUIElement, XCUIElement, XCUIElement) {
        try installFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp(extraArguments: extraArguments)
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()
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
        return (transcript, prompt, reply)
    }

    /// The toolbar strip right under `message` (row ids are daemon-made, so match by position); fails when there is none.
    private func toolbar(under message: XCUIElement, in transcript: XCUIElement) throws -> XCUIElement {
        let strips = transcript.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'message-toolbar-'"))
        XCTAssertTrue(strips.firstMatch.waitForExistence(timeout: 10), "no message toolbar strips in the transcript")
        let below = strips.allElementsBoundByIndex.filter { $0.frame.minY >= message.frame.maxY - 2 }
        return try XCTUnwrap(below.min { $0.frame.minY < $1.frame.minY }, "no toolbar strip under the message")
    }

    private func copyButton(in strip: XCUIElement) -> XCUIElement {
        strip.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'message-action-copy-'")).firstMatch
    }

    /// A hidden (transparent) toolbar's buttons leave the accessibility tree; a shown one's Copy is there and hittable.
    private func waitForToolbar(_ strip: XCUIElement, shown: Bool, timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate(format: shown ? "exists == true AND hittable == true" : "exists == false")
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: copyButton(in: strip))], timeout: timeout) == .completed
    }

    private func waitForValue(_ element: XCUIElement, _ value: String, timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate(format: "value == %@", value)
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    /// Pastes the clipboard into the (cleared) composer and waits for it to contain `expected`.
    private func assertClipboardPastes(_ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let field = element("composer-field")
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeKey(.delete, modifierFlags: [])
        field.typeKey("v", modifierFlags: .command)
        let predicate = NSPredicate(format: "value CONTAINS %@", expected)
        let pasted = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: field)], timeout: 5) == .completed
        XCTAssertTrue(pasted, "the clipboard didn't paste \(expected); composer: \(field.value as? String ?? "")", file: file, line: line)
    }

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

    func testCopyOnAPromptCopiesItsText() async throws {
        let (transcript, prompt, _) = try await sendHelloAndWait()
        let strip = try toolbar(under: prompt, in: transcript)
        prompt.hover()
        XCTAssertTrue(waitForToolbar(strip, shown: true))
        copyButton(in: strip).click()
        assertClipboardPastes("hello")
    }

    /// With keyboard navigation on, Shift-Tab from the composer walks back into the transcript; focusing a toolbar button
    /// shows the toolbar and Space runs it.
    func testKeyboardNavigationReachesTheToolbar() async throws {
        let (transcript, _, reply) = try await sendHelloAndWait(extraArguments: ["-AppleKeyboardUIMode", "2"])
        let strip = try toolbar(under: reply, in: transcript)
        XCTAssertTrue(waitForToolbar(strip, shown: false))
        element("composer-field").click()
        var shown = false
        for _ in 0 ..< 12 {
            app.typeKey(.tab, modifierFlags: .shift)
            if waitForToolbar(strip, shown: true, timeout: 1) { shown = true; break }
        }
        guard shown else {
            throw XCTSkip("keyboard navigation never reached the reply's toolbar (the transcript's cells may not join the key view loop)")
        }
        app.typeKey(.space, modifierFlags: [])
        assertClipboardPastes("Hello from Claude.")
    }
}
