import XCTest

/// An Edit/Write row opens fully collapsed (no diff, no preview); a click on it shows the diff, another hides it.
final class EditCollapsedUITests: PercolatorUITestCase {
    private func value(of element: XCUIElement, is expected: String) -> Bool {
        let predicate = NSPredicate(format: "value == %@", expected)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 10) == .completed
    }

    func testAnEditOpensCollapsedAndClickingItShowsTheDiff() async throws {
        try installEditFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("write it")
        element("composer-send").click()
        let transcript = app.scrollViews["transcript"].firstMatch
        XCTAssertTrue(transcript.staticTexts["THE-END-MARKER"].firstMatch.waitForExistence(timeout: 30), "the turn never finished")

        openTurnFolds(in: transcript)
        let tool = transcript.descendants(matching: .any).matching(identifier: "tool-line-toolu_edit").firstMatch
        let diffLine = transcript.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "let value1 = 1")).firstMatch
        XCTAssertTrue(tool.waitForExistence(timeout: 10))
        XCTAssertTrue(value(of: tool, is: "Collapsed"))
        XCTAssertFalse(diffLine.exists, "a closed edit shows its diff")

        tool.click()
        XCTAssertTrue(value(of: tool, is: "Expanded"), "clicking the row didn't expand it")
        XCTAssertTrue(diffLine.waitForExistence(timeout: 10), "the expanded row shows no diff")

        tool.click()
        XCTAssertTrue(value(of: tool, is: "Collapsed"))
    }

    /// #851: an expanded diff names its file (relative to the session's folder), Copy puts the diff on the clipboard, and
    /// Open in Diff Tab opens the Diff tab.
    func testADiffBlockHasAHeaderWithCopyAndOpenInDiffPane() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        // The daemon stores the project's realpath (`/private/var/...`): the agent's file path must read the same to be under it.
        let file = daemon.home.appending(path: "repos/demo/values.swift").resolvingSymlinksInPath()
        try installEditFakeClaude(filePath: file.path)
        launchApp()
        selectRootAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("write it")
        element("composer-send").click()
        let transcript = app.scrollViews["transcript"].firstMatch
        XCTAssertTrue(transcript.staticTexts["THE-END-MARKER"].firstMatch.waitForExistence(timeout: 30), "the turn never finished")

        openTurnFolds(in: transcript)
        let tool = transcript.descendants(matching: .any).matching(identifier: "tool-line-toolu_edit").firstMatch
        XCTAssertTrue(tool.waitForExistence(timeout: 10))
        tool.click()
        let title = transcript.staticTexts.matching(NSPredicate(format: "value == %@", "values.swift")).firstMatch
        let named = transcript.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "values.swift"))
        XCTAssertTrue(title.waitForExistence(timeout: 10),
                      "the diff has no header naming its file: \(named.allElementsBoundByIndex.map { $0.value as? String ?? "" })")

        let copy = transcript.buttons.matching(identifier: "code-block-copy").firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 10))
        // The row animates open: Copy is placed where the layout puts it, and hittable once the transcript settles.
        let settled = NSPredicate(format: "isHittable == true")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: settled, object: copy)], timeout: 10), .completed,
                       "Copy never became hittable: button \(copy.frame), transcript \(transcript.frame), window \(app.windows.firstMatch.frame)")
        copy.click()
        XCTAssertTrue(waitForValue(copy, "Copied"), "Copy didn't confirm after the click")
        assertClipboardPastes("+let value1 = 1")

        let open = transcript.buttons.matching(identifier: "diff-block-open").firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 10), "a file under the folder offers no Open in Diff Tab")
        open.click()
        XCTAssertTrue(element("diff-surface").waitForExistence(timeout: 15), "Open in Diff Tab opened no Diff tab")
    }
}
