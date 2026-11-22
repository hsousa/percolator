import XCTest

/// A reply's fenced code blocks (#92): each header names its language beside its logo (or a generic symbol for an unknown
/// tag) and its copy button puts that block's code on the clipboard.
final class CodeBlockUITests: PercolatorUITestCase {
    /// The recorded text turn with its reply replaced by a `swift`, a `py` and an unknown-tag block (JSON-escaped).
    private func installCodeReply() throws {
        let reply = [
            "Three blocks:",
            "```swift\\nlet greeting = \\\"hi\\\"\\n```",
            "```py\\nprint(\\\"from the block\\\")\\n```",
            "```cobol\\nDISPLAY 'HI'.\\n```",
        ].joined(separator: "\\n\\n")
        let turn = try String(contentsOf: Self.textTurnFixture, encoding: .utf8)
            .replacingOccurrences(of: "Hello from Claude.", with: reply)
        try installFakeClaude(turn: turn)
    }

    func testCodeBlocksShowTheirLanguageAndCopyTheirCode() async throws {
        try installCodeReply()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp(extraArguments: ["-PercolatorMessageConfirmationSeconds", "4"])
        selectRootAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("hello")
        element("composer-send").click()

        let transcript = app.scrollViews["transcript"].firstMatch
        let python = transcript.staticTexts.matching(NSPredicate(format: "value CONTAINS 'from the block'")).firstMatch
        XCTAssertTrue(python.waitForExistence(timeout: 20), "no code blocks in the reply")

        // Before any assertion: a failure ends the runner, and the picture is what a reviewer looks at.
        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        screenshot.name = "code-block-headers"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        let labels = transcript.staticTexts.matching(identifier: "code-block-language")
        // Transcript cell text reads as `value` (its `label` is empty), as the reply lookups above.
        XCTAssertEqual(labels.allElementsBoundByIndex.map { $0.value as? String ?? "" }, ["Swift", "Python", "cobol"])

        // The second block's button copies the second block's code.
        let copies = transcript.buttons.matching(identifier: "code-block-copy")
        XCTAssertEqual(copies.count, 3, "not one copy button per block")
        let copy = copies.element(boundBy: 1)
        copy.click()
        XCTAssertTrue(waitForValue(copy, "Copied"), "Copy didn't confirm after the click")

        assertClipboardPastes("print(\"from the block\")")
        // Only that block: neither neighbour's code came along.
        let pasted = element("composer-field").value as? String ?? ""
        XCTAssertFalse(pasted.contains("greeting") || pasted.contains("DISPLAY"), "copied more than one block: \(pasted)")
    }

    /// #859: a Markdown block wraps by default (Wrap reads On) and offers Preview; a code block scrolls (Wrap reads Off) and
    /// offers none. Each toggle flips its own block, and Preview swaps the source for the rendered prose.
    func testWrapAndPreviewTogglePerBlock() async throws {
        let reply = [
            "Two blocks:",
            "```md\\n# Heading text\\n\\nSome **prose** here\\n```",
            "```swift\\nlet answer = 42\\n```",
        ].joined(separator: "\\n\\n")
        let turn = try String(contentsOf: Self.textTurnFixture, encoding: .utf8)
            .replacingOccurrences(of: "Hello from Claude.", with: reply)
        try installFakeClaude(turn: turn)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("hello")
        element("composer-send").click()

        let transcript = app.scrollViews["transcript"].firstMatch
        XCTAssertTrue(transcript.staticTexts.matching(NSPredicate(format: "value CONTAINS 'answer'")).firstMatch
            .waitForExistence(timeout: 20), "no code blocks in the reply")
        let wraps = transcript.buttons.matching(identifier: "code-block-wrap")
        XCTAssertEqual(wraps.count, 2, "one Wrap per block")
        XCTAssertEqual(wraps.element(boundBy: 0).value as? String, "On", "prose fences wrap by default")
        XCTAssertEqual(wraps.element(boundBy: 1).value as? String, "Off", "code scrolls by default")
        let previews = transcript.buttons.matching(identifier: "code-block-preview")
        XCTAssertEqual(previews.count, 1, "Preview only on the Markdown block")

        wraps.element(boundBy: 1).click()
        XCTAssertTrue(waitForValue(wraps.element(boundBy: 1), "On"), "Wrap didn't turn on")
        XCTAssertEqual(wraps.element(boundBy: 0).value as? String, "On", "the other block changed")

        previews.element(boundBy: 0).click()
        XCTAssertTrue(waitForValue(previews.element(boundBy: 0), "On"), "Preview didn't turn on")
        let source = transcript.staticTexts.matching(NSPredicate(format: "value CONTAINS '# Heading text'"))
        XCTAssertEqual(source.count, 0, "the Markdown source stayed after Preview")
        XCTAssertEqual(transcript.buttons.matching(identifier: "code-block-wrap").count, 1,
                       "no Wrap on a block showing its preview")
    }
}
