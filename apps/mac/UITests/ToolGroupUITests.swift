import XCTest

/// #846: a run of tool calls is one group row: it opens to one entry line per call, an entry opens to its call's body,
/// and both close again. #1508: a finished turn's work folds under one line that opens to it.
final class ToolGroupUITests: PercolatorUITestCase {
    private func value(of element: XCUIElement, is expected: String) -> Bool {
        let predicate = NSPredicate(format: "value == %@", expected)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 10) == .completed
    }

    private func gone(_ element: XCUIElement) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter().wait(for: [expectation], timeout: 10) == .completed
    }

    func testATurnFoldAndAGroupOpenToTheirStepsAndACallToItsBody() async throws {
        try installToolRunFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("run them")
        element("composer-send").click()
        let transcript = app.scrollViews["transcript"].firstMatch
        XCTAssertTrue(transcript.staticTexts["THE-END-MARKER"].firstMatch.waitForExistence(timeout: 30), "the turn never finished")

        func any(_ id: String) -> XCUIElement { transcript.descendants(matching: .any).matching(identifier: id).firstMatch }
        let fold = transcript.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'turn-fold-'")).firstMatch
        XCTAssertTrue(fold.waitForExistence(timeout: 10), "the finished turn has no fold")
        XCTAssertTrue(value(of: fold, is: "Collapsed"))
        XCTAssertTrue(fold.label.hasPrefix("Worked"), fold.label)
        let group = any("tool-group-toolu_g1")
        XCTAssertFalse(group.exists, "a closed fold shows the turn's work")
        fold.click()
        XCTAssertTrue(value(of: fold, is: "Expanded"), "the fold didn't open")
        XCTAssertTrue(group.waitForExistence(timeout: 10), "three calls in a row are no group")
        XCTAssertTrue(value(of: group, is: "Collapsed"))
        XCTAssertTrue(group.label.hasPrefix("Ran 3 commands"), group.label)
        XCTAssertFalse(any("tool-line-toolu_g1").exists, "a closed group shows no entries")

        group.click()
        XCTAssertTrue(value(of: group, is: "Expanded"))
        let entry = any("tool-line-toolu_g2")
        XCTAssertTrue(entry.waitForExistence(timeout: 10), "the open group lists no entries")
        XCTAssertTrue(any("tool-line-toolu_g1").exists && any("tool-line-toolu_g3").exists)
        XCTAssertTrue(value(of: entry, is: "Collapsed"))
        XCTAssertFalse(any("tool-output-toolu_g2").exists)

        entry.click()
        XCTAssertTrue(value(of: entry, is: "Expanded"), "the entry didn't open")
        XCTAssertTrue(value(of: group, is: "Expanded"))

        entry.click()
        XCTAssertTrue(value(of: entry, is: "Collapsed"))
        group.click()
        XCTAssertTrue(value(of: group, is: "Collapsed"))
        XCTAssertTrue(gone(any("tool-line-toolu_g2")), "the entries stayed under a closed group")
        fold.click()
        XCTAssertTrue(value(of: fold, is: "Collapsed"))
        XCTAssertTrue(gone(group), "the turn's work stayed under a closed fold")
        XCTAssertTrue(transcript.staticTexts["THE-END-MARKER"].firstMatch.exists, "the answer hid with the work")
    }
}
