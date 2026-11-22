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
}
