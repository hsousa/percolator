import XCTest

/// #858: a closed Edit/Write row previews its diff under the title; a click on the preview expands the row.
final class EditPreviewUITests: PercolatorUITestCase {
    private func value(of element: XCUIElement, is expected: String) -> Bool {
        let predicate = NSPredicate(format: "value == %@", expected)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 10) == .completed
    }

    func testAClosedEditShowsItsPreviewAndClickingItExpandsTheRow() async throws {
        try installEditFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHomeAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("write it")
        element("composer-send").click()
        let transcript = app.scrollViews["transcript"].firstMatch
        XCTAssertTrue(transcript.staticTexts["THE-END-MARKER"].firstMatch.waitForExistence(timeout: 30), "the turn never finished")

        let tool = transcript.descendants(matching: .any).matching(identifier: "tool-line-toolu_edit").firstMatch
        let preview = transcript.descendants(matching: .any).matching(identifier: "tool-preview-toolu_edit").firstMatch
        XCTAssertTrue(tool.waitForExistence(timeout: 10))
        XCTAssertTrue(preview.waitForExistence(timeout: 10), "a closed edit shows no diff preview")
        XCTAssertTrue(value(of: tool, is: "Collapsed"))
        XCTAssertTrue(preview.label.contains("12 more lines"), "the preview doesn't say how much is left: \(preview.label)")

        preview.click()
        XCTAssertTrue(value(of: tool, is: "Expanded"), "clicking the preview didn't expand the row")
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: preview)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed, "the preview stayed over the expanded diff")

        tool.click()
        XCTAssertTrue(value(of: tool, is: "Collapsed"))
        XCTAssertTrue(preview.waitForExistence(timeout: 10), "the preview didn't come back when the row closed")
    }
}
