import XCTest

/// #846: a run of tool calls is one group row: it opens to one entry line per call, an entry opens to its call's body,
/// and both close again.
final class ToolGroupUITests: PercolatorUITestCase {
    private func value(of element: XCUIElement, is expected: String) -> Bool {
        let predicate = NSPredicate(format: "value == %@", expected)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 10) == .completed
    }

    private func gone(_ element: XCUIElement) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter().wait(for: [expectation], timeout: 10) == .completed
    }

    func testAGroupOpensToItsCallsAndACallOpensToItsBody() async throws {
        try installToolRunFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHomeAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("run them")
        element("composer-send").click()
        let transcript = app.scrollViews["transcript"].firstMatch
        XCTAssertTrue(transcript.staticTexts["THE-END-MARKER"].firstMatch.waitForExistence(timeout: 30), "the turn never finished")

        func any(_ id: String) -> XCUIElement { transcript.descendants(matching: .any).matching(identifier: id).firstMatch }
        let group = any("tool-group-toolu_g1")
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
    }
}
