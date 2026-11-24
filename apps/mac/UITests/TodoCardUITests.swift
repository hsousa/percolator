import XCTest

/// #363: the agent's task list is one card, the transcript's last row: below every turn, folding from its header (a
/// pinned view keeps the bottom, so unfolding reveals it), one line once all tasks are done, gone with the next prompt.
final class TodoCardUITests: PercolatorUITestCase {
    func testTheCardIsTheLastRowFoldsAndGoesOnceDone() async throws {
        try installTodoFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let transcript = app.scrollViews["transcript"].firstMatch
        func send(_ text: String, awaiting reply: String) -> XCUIElement {
            field.click()
            field.typeText(text)
            element("composer-send").click()
            let marker = transcript.staticTexts[reply].firstMatch
            XCTAssertTrue(marker.waitForExistence(timeout: 20), "\(reply) never arrived")
            return marker
        }
        let card = transcript.descendants(matching: .any).matching(identifier: "todo-card").firstMatch
        let firstRow = transcript.descendants(matching: .any).matching(identifier: "todo-row-0").firstMatch

        // Turn 1 writes the list: the card follows its reply, open, inside the transcript, in view.
        let first = send("go", awaiting: "FIRST-REPLY")
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        expect(card, value: "Expanded", label: "0 of 2 tasks done")
        expect(firstRow, value: "In progress: Doing the first step")
        XCTAssertGreaterThan(card.frame.minY, first.frame.maxY - 1, "the card sits below the reply")

        // The header folds the list away and back; unfolded, the whole card is in view (the view kept the bottom).
        card.click()
        expect(card, value: "Collapsed")
        XCTAssertTrue(firstRow.waitForNonExistence(timeout: 10))
        card.click()
        expect(card, value: "Expanded")
        XCTAssertTrue(firstRow.waitForExistence(timeout: 10))
        let lastRow = transcript.descendants(matching: .any).matching(identifier: "todo-row-1").firstMatch
        XCTAssertTrue(lastRow.waitForExistence(timeout: 10))
        XCTAssertLessThanOrEqual(lastRow.frame.maxY, transcript.frame.maxY + 1, "unfolding didn't reveal the card")

        // Turn 2 doesn't touch the list: the card is still the last row, below the new reply.
        let second = send("next", awaiting: "SECOND-REPLY")
        XCTAssertGreaterThan(card.frame.minY, second.frame.maxY - 1, "the card isn't the last row")

        // Turn 3 finishes every task: one line, still last.
        let third = send("finish", awaiting: "THIRD-REPLY")
        expect(card, value: "Collapsed", label: "2 of 2 tasks done")
        XCTAssertGreaterThan(card.frame.minY, third.frame.maxY - 1, "the card isn't the last row")

        // The next prompt dismisses the finished list.
        _ = send("bye", awaiting: "FOURTH-REPLY")
        XCTAssertTrue(card.waitForNonExistence(timeout: 10), "a finished list outlived the next prompt")
    }

    private func expect(_ element: XCUIElement, value: String? = nil, label: String? = nil, line: UInt = #line) {
        var clauses: [String] = []
        var arguments: [Any] = []
        if let value { clauses.append("value == %@"); arguments.append(value) }
        if let label { clauses.append("label == %@"); arguments.append(label) }
        let predicate = NSPredicate(format: clauses.joined(separator: " AND "), argumentArray: arguments)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 10)
        XCTAssertEqual(result, .completed, "expected \(clauses) \(arguments); found label \(element.label), value \(String(describing: element.value)), exists \(element.exists)", line: line)
    }
}
