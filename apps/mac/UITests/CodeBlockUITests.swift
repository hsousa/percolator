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
        selectHomeAgent(timeout: 20)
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
}
