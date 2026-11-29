import XCTest

/// The palette on iOS (#1082) against a fixture daemon: the bottom bar's ⌕ opens it as a sheet (compact), typing
/// searches every plugin, a tap runs a row's first action, a long-press lists all of them (no New Window on an iPhone),
/// a scope chip narrows it, and a swipe down closes it.
final class PaletteUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Paired with a fixture, its sessions listed.
    private func launch() async throws -> XCUIApplication {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"]))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "session-row-feature").waitForExistence(timeout: 30))
        return app
    }

    /// Opens the palette from the bottom bar and types `query`.
    private func open(_ app: XCUIApplication, typing query: String? = nil) {
        let button = element(app, "shell.palette")
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.tap()
        let field = element(app, "palette-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        if let query {
            field.tap()
            field.typeText(query)
        }
    }

    private func sessionRow(_ app: XCUIApplication, named name: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'palette-row-session:' AND label BEGINSWITH %@", name)).firstMatch
    }

    func testTheButtonOpensItTypingSearchesAndATapOpensTheSession() async throws {
        let app = try await launch()
        open(app, typing: "feature")
        let row = sessionRow(app, named: "feature")
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()

        XCTAssertTrue(element(app, "palette").waitForNonExistence(timeout: 10), "running a row closes the palette")
        let detail = element(app, "session.detail")
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
        XCTAssertEqual(detail.label, "feature")
    }

    func testALongPressListsEveryActionAndRunsThePickedOne() async throws {
        let app = try await launch()
        open(app, typing: "feature")
        let row = sessionRow(app, named: "feature")
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.press(forDuration: 1)

        let terminal = app.buttons["New Terminal"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Copy Path"].exists)
        XCTAssertTrue(app.buttons["Archive Session"].exists)
        XCTAssertFalse(app.buttons["Open in New Window"].exists, "an iPhone has one window")
        XCTAssertFalse(app.buttons["Reveal in Finder"].exists, "no Finder here")
        terminal.tap()

        XCTAssertTrue(element(app, "palette").waitForNonExistence(timeout: 10))
        let detail = element(app, "session.detail")
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
        XCTAssertEqual(detail.label, "feature")
        // The new terminal has focus: compact shows it (a placeholder until the iOS terminal).
        let placeholder = element(app, "workspace.placeholder")
        XCTAssertTrue(placeholder.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testAScopeChipNarrowsItAndASwipeDownClosesIt() async throws {
        let app = try await launch()
        open(app)
        XCTAssertTrue(element(app, "palette-section-commands").waitForExistence(timeout: 10), app.debugDescription)

        let chip = element(app, "palette-scope-sessions")
        XCTAssertTrue(chip.exists)
        XCTAssertGreaterThanOrEqual(chip.frame.height, 44, "a full touch target")
        XCTAssertGreaterThanOrEqual(chip.frame.width, 44)
        chip.tap()
        XCTAssertTrue(waitForValue(chip, "selected"))
        // Every session for an empty query (the home session is named after its project).
        XCTAssertTrue(sessionRow(app, named: "demo").waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(sessionRow(app, named: "feature").exists)
        XCTAssertFalse(element(app, "palette-section-commands").exists, "only the scope's sections")
        chip.tap()
        XCTAssertTrue(element(app, "palette-section-commands").waitForExistence(timeout: 5), "tapped again: the root")

        // Drag the sheet by its top bar to the bottom of the screen.
        let top = app.navigationBars["Search"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        top.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        XCTAssertTrue(element(app, "palette").waitForNonExistence(timeout: 10), "a swipe down closes it")
        XCTAssertTrue(element(app, "session-row-feature").exists)
    }

    private func waitForValue(_ element: XCUIElement, _ value: String) -> Bool {
        let predicate = NSPredicate(format: "value == %@", value)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 5) == .completed
    }
}
