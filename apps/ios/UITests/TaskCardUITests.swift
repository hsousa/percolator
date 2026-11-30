import XCTest

/// #926: the agent's task list on iOS is the Mac's card (#363), drawn by the shared transcript: the last row, folding
/// from its header, one line once every task is done, gone with the next prompt. The composer's tasks chip opens the
/// agent's Tasks tab.
final class TaskCardUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func transcript(_ app: XCUIApplication) -> XCUIElement { app.collectionViews["transcript"].firstMatch }

    private func transcriptText(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        transcript(app).descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Drawn rows' elements aren't hittable to XCUITest (#643 E): taps go to coordinates, the touch a person makes.
    private func press(_ element: XCUIElement) {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    private func expect(
        _ element: XCUIElement, value: String? = nil, label: String? = nil, in app: XCUIApplication, line: UInt = #line
    ) {
        var clauses: [String] = []
        var arguments: [Any] = []
        if let value { clauses.append("value == %@"); arguments.append(value) }
        if let label { clauses.append("label == %@"); arguments.append(label) }
        let predicate = NSPredicate(format: clauses.joined(separator: " AND "), argumentArray: arguments)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 10)
        XCTAssertEqual(result, .completed, "expected \(clauses) \(arguments); found label \(element.label), value "
            + "\(String(describing: element.value)), exists \(element.exists)\n\(app.debugDescription)", line: line)
    }

    /// The fixture's root agent on screen, its seeded turn's closing text shown.
    private func openAgent(_ turn: FixtureSpec.FakeTurn, awaiting reply: String) async throws -> XCUIApplication {
        let fixture = try await startFixture(FixtureSpec(project: "demo", fakeClaudeTurn: turn))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-demo")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(transcriptText(app, containing: reply).waitForExistence(timeout: 30), app.debugDescription)
        return app
    }

    func testTheCardIsTheLastRowFoldsAndGoesOnceDone() async throws {
        let app = try await openAgent(.todos, awaiting: "Planned the work in two steps.")
        let card = transcript(app).descendants(matching: .any)["todo-card"].firstMatch
        let firstRow = transcript(app).descendants(matching: .any)["todo-row-0"].firstMatch

        // The seeded turn wrote the list: the card follows its reply, open.
        XCTAssertTrue(card.waitForExistence(timeout: 10), app.debugDescription)
        expect(card, value: "Expanded", label: "0 of 2 tasks done", in: app)
        expect(firstRow, label: "In progress: Doing the first step", in: app)
        let planned = transcriptText(app, containing: "Planned the work in two steps.")
        XCTAssertGreaterThan(card.frame.minY, planned.frame.maxY - 1, "the card sits below the reply")

        // The header folds the list away and back.
        press(card)
        expect(card, value: "Collapsed", in: app)
        XCTAssertTrue(firstRow.waitForNonExistence(timeout: 10), app.debugDescription)
        press(card)
        expect(card, value: "Expanded", in: app)
        XCTAssertTrue(firstRow.waitForExistence(timeout: 10), app.debugDescription)

        let field = element(app, "composer-field")
        func send(_ text: String, awaiting reply: String) -> XCUIElement {
            field.tap()
            field.typeText(text)
            element(app, "composer-send").tap()
            let marker = transcriptText(app, containing: reply)
            XCTAssertTrue(marker.waitForExistence(timeout: 20), "\(reply) never arrived: \(app.debugDescription)")
            return marker
        }

        // The next turn finishes every task: one line, still the last row.
        let finished = send("finish", awaiting: "Finished both steps.")
        expect(card, value: "Collapsed", label: "2 of 2 tasks done", in: app)
        XCTAssertGreaterThan(card.frame.minY, finished.frame.maxY - 1, "the card isn't the last row")

        // The next prompt dismisses the finished list.
        _ = send("thanks", awaiting: "Nothing left to do.")
        XCTAssertTrue(card.waitForNonExistence(timeout: 10), "a finished list outlived the next prompt")
    }

    /// The composer's tasks chip counts the running command and opens the agent's Tasks tab, which lists it.
    func testTheTasksChipOpensTheTasksTab() async throws {
        let app = try await openAgent(.backgroundTask, awaiting: "Started the build in the background.")
        let chip = element(app, "tasks-chip")
        XCTAssertTrue(chip.waitForExistence(timeout: 20), app.debugDescription)
        chip.tap()
        XCTAssertTrue(element(app, "tasks-list").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element(app, "task-row-cmd1").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element(app, "task-stop-cmd1").exists, "a running command can be stopped")
    }
}
