import XCTest

/// Spaces on the phone (#1582) against a fixture daemon: the chips, New and Edit Space, Move to Space, Move Left, both
/// ways of removing a space, and a notification that opens a session of another space. The list only follows the
/// daemon's layout, so what it shows is what the daemon has.
final class SpacesUITests: PercolatorCompanionUITestCase {
    private var app: XCUIApplication!

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private func chip(_ name: String) -> XCUIElement { app.buttons["space-chip-\(name)"].firstMatch }

    /// Whether a row comes on screen, or goes. Not `exists`: XCUITest also lists what VoiceOver doesn't get, the other
    /// spaces' lists (parked outside the window) and the rows they no longer use.
    private func shows(_ id: String, onScreen: Bool = true, timeout: TimeInterval = 10) -> Bool {
        let there = NSPredicate { _, _ in (self.row(id) != nil) == onScreen }
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: there, object: nil)], timeout: timeout) == .completed
    }

    private func row(_ id: String) -> XCUIElement? {
        let screen = app.frame
        return app.descendants(matching: .any).matching(identifier: id).allElementsBoundByIndex.first { $0.exists && $0.frame.intersects(screen) }
    }

    /// Group Work [alpha] and loose `loose`, all in Main.
    private func open(_ spec: FixtureSpec? = nil, textSize: String? = nil) async throws -> Fixture {
        let fixture = try await startFixture(spec ?? FixtureSpec(project: "loose", group: .init(name: "Work", projects: ["alpha"])))
        app = launchApp(pairedWith: fixture, textSize: textSize)
        XCTAssertTrue(element("project-header-\(fixture.project)").waitForExistence(timeout: 30), app.debugDescription)
        return fixture
    }

    private func menu(on target: XCUIElement, choose item: String, file: StaticString = #filePath, line: UInt = #line) {
        target.press(forDuration: 1.2)
        let button = app.buttons[item].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no \(item) in the menu", file: file, line: line)
        button.tap()
    }

    /// New Space from the host popover (one space: no chips) or the chips' own button.
    private func create(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        if app.buttons["space-add"].exists {
            app.buttons["space-add"].tap()
        } else {
            app.buttons["host-button"].tap()
            let item = app.buttons["host-new-space"]
            XCTAssertTrue(item.waitForExistence(timeout: 5), "no New Space…", file: file, line: line)
            item.tap()
        }
        let field = app.textFields["space-name-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no New Space form", file: file, line: line)
        field.tap()
        field.typeText(name)
        app.buttons["space-form-save"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), "the form stayed", file: file, line: line)
        XCTAssertTrue(chip(name).waitForExistence(timeout: 10), "no chip", file: file, line: line)
        XCTAssertTrue(chip(name).isSelected, "the new space isn't shown", file: file, line: line)
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testCreatingSwitchingEditingAndReordering() async throws {
        _ = try await open()
        XCTAssertFalse(element("space-chips").exists, "one space shows chips")
        app.buttons["host-button"].tap()
        XCTAssertTrue(app.buttons["host-new-space"].waitForExistence(timeout: 5))
        app.buttons["host-new-space"].tap()
        let field = app.textFields["space-name-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no New Space form")
        XCTAssertFalse(app.buttons["space-form-save"].isEnabled, "Create without a name")
        field.typeText("main")
        XCTAssertTrue(element("space-form-problem").waitForExistence(timeout: 5), "no duplicate-name message")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "Side")
        app.buttons["space-color-purple"].tap()
        XCTAssertTrue(app.buttons["space-color-purple"].isSelected)
        // Typed as is: no capital, or an exact name finds nothing.
        let search = app.textFields["icon-picker-search"]
        search.tap()
        search.typeText("figure.run")
        let typed = app.buttons["icon-picker-symbol-figure.run"]
        XCTAssertTrue(typed.waitForExistence(timeout: 5), "a typed symbol name finds nothing: \(search.value ?? "")")
        typed.tap()
        attach("space-form")
        app.buttons["space-form-save"].tap()

        // Shown, empty; Main comes back with its projects and its list, no session pushed.
        XCTAssertTrue(chip("Side").waitForExistence(timeout: 10))
        XCTAssertTrue(chip("Side").isSelected)
        XCTAssertTrue(shows("project-header-loose", onScreen: false))
        attach("empty-space")
        chip("Main").tap()
        XCTAssertTrue(shows("project-header-loose"))
        XCTAssertTrue(chip("Main").isSelected)
        attach("main-space")

        menu(on: chip("Side"), choose: "space-menu-edit")
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no Edit Space form")
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "Play")
        app.buttons["space-form-save"].tap()
        XCTAssertTrue(chip("Play").waitForExistence(timeout: 10), "the space wasn't renamed")
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))

        menu(on: chip("Play"), choose: "space-menu-move-left")
        let first = NSPredicate { _, _ in self.chip("Play").frame.minX < self.chip("Main").frame.minX }
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: first, object: nil)], timeout: 10)
        XCTAssertTrue(chip("Main").isSelected, "a reorder switched the space")
    }

    /// The list follows the finger: let go early it goes back, past the middle or flicked it goes on; the ends hold.
    func testSwipingBetweenSpaces() async throws {
        _ = try await open()
        create("Side")
        chip("Main").tap()
        let loose = "project-header-loose"
        XCTAssertTrue(shows(loose))
        let title = app.navigationBars.firstMatch.staticTexts.firstMatch
        let titleFrame = title.frame
        XCTAssertFalse(titleFrame.isEmpty, "no title")
        let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.6))
        func drag(_ dx: CGFloat, _ dy: CGFloat = 0) {
            start.press(forDuration: 0.02, thenDragTo: start.withOffset(CGVector(dx: dx, dy: dy)), withVelocity: 250, thenHoldForDuration: 0.4)
        }
        drag(-90)
        XCTAssertTrue(chip("Main").isSelected, "a short drag switched")
        XCTAssertTrue(shows(loose), "the list didn't come back")
        drag(-60, 150)
        XCTAssertTrue(chip("Main").isSelected, "a vertical drag switched")
        drag(-240)
        XCTAssertTrue(shows(loose, onScreen: false), "past the middle it stayed")
        XCTAssertTrue(chip("Side").isSelected)
        XCTAssertFalse(element("workspace.tabs").exists, "a swipe opened a session")
        XCTAssertEqual(title.frame, titleFrame, "the title went with the list")
        attach("swiped")
        // From an empty list; nothing is past the last one.
        let window = app.windows.firstMatch
        window.swipeLeft()
        XCTAssertTrue(chip("Side").isSelected)
        window.swipeRight()
        XCTAssertTrue(shows(loose), "a flick didn't switch")
        XCTAssertTrue(chip("Main").isSelected)
        // Rows still take taps after it.
        try XCTUnwrap(row("group-header-Work")).tap()
        XCTAssertTrue(shows("project-header-alpha", onScreen: false), "the group didn't collapse")
        try XCTUnwrap(row("session-row-loose")).tap()
        XCTAssertTrue(element("workspace.tabs").waitForExistence(timeout: 10), "the session didn't open")
    }

    func testMovingAProjectAndRemovingItsSpaceEitherWay() async throws {
        _ = try await open()
        create("Side")
        chip("Main").tap()
        let loose = "project-header-loose", alpha = "project-header-alpha"
        XCTAssertTrue(shows(loose))
        try moveToSide(loose)
        XCTAssertTrue(shows(loose, onScreen: false), "the project stayed in Main")
        // The group goes with its project.
        try moveToSide("group-header-Work")
        XCTAssertTrue(shows(alpha, onScreen: false), "the group stayed in Main")
        chip("Side").tap()
        XCTAssertTrue(shows(loose) && shows(alpha), "Side doesn't list both")

        // Moved back to the neighbour; one space is left, so the chips go.
        menu(on: chip("Side"), choose: "space-menu-remove")
        XCTAssertTrue(element("remove-space-summary").waitForExistence(timeout: 10), "no question")
        attach("remove-space")
        app.buttons["remove-space-confirm"].tap()
        XCTAssertTrue(element("space-chips").waitForNonExistence(timeout: 10), "the space wasn't removed")
        XCTAssertTrue(shows(loose) && shows(alpha), "its projects didn't move")
        attach("one-space-again")

        // With its project; the rest stays.
        create("Side")
        chip("Main").tap()
        XCTAssertTrue(shows(loose))
        try moveToSide(loose)
        XCTAssertTrue(shows(loose, onScreen: false))
        menu(on: chip("Side"), choose: "space-menu-remove")
        let removes = app.buttons["Remove projects from Percolator"].firstMatch
        XCTAssertTrue(removes.waitForExistence(timeout: 10))
        removes.tap()
        XCTAssertTrue(element("remove-space-detail").waitForExistence(timeout: 5), "it doesn't say what goes")
        app.buttons["remove-space-confirm"].tap()
        XCTAssertTrue(element("space-chips").waitForNonExistence(timeout: 20), "the space wasn't removed")
        XCTAssertTrue(shows(alpha))
        XCTAssertTrue(shows(loose, onScreen: false), "its project is still listed")

        // An empty one goes without a question.
        create("Empty")
        menu(on: chip("Empty"), choose: "space-menu-remove")
        XCTAssertTrue(element("space-chips").waitForNonExistence(timeout: 10))
        XCTAssertTrue(shows(alpha))
    }

    func testThePaletteSwitchesToASpace() async throws {
        _ = try await open()
        create("Side")
        func pick(_ text: String, _ label: String) {
            element("shell.palette").tap()
            let field = element("palette-field")
            XCTAssertTrue(field.waitForExistence(timeout: 10), "no palette")
            field.typeText(text)
            let row = app.descendants(matching: .any).matching(
                NSPredicate(format: "identifier BEGINSWITH 'palette-row-space' AND label BEGINSWITH %@", label)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), "no row for \(label)")
            row.tap()
        }
        pick("Main", "Main")
        XCTAssertTrue(shows("project-header-loose"), "Main didn't show")
        XCTAssertTrue(chip("Main").isSelected)

        pick("Side", "Side")
        XCTAssertTrue(shows("project-header-loose", onScreen: false), "Side didn't show")
        XCTAssertTrue(chip("Side").isSelected)
    }

    private func moveToSide(_ id: String, file: StaticString = #filePath, line: UInt = #line) throws {
        menu(on: try XCTUnwrap(row(id), file: file, line: line), choose: "sidebar-menu-move-to-space", file: file, line: line)
        // The menu's own item: the chip carries the same label.
        let side = app.buttons.matching(NSPredicate(format: "label == 'Side' AND identifier != 'space-chip-Side'")).firstMatch
        XCTAssertTrue(side.waitForExistence(timeout: 5), "Move to Space doesn't list Side", file: file, line: line)
        side.tap()
    }

    func testANotificationShowsItsSessionsSpace() async throws {
        let fixture = try await open(FixtureSpec(project: "demo", sessions: ["main", "asks"], fakeClaudeTurn: .text))
        create("Side")
        let asks = try XCTUnwrap(fixture.sessions.first { $0.name == "asks" })
        try await harness.prompt(fixture, session: asks.id, text: FixtureSpec.FakeTurn.approval.prompt)
        XCTAssertTrue(element("debug.notification").waitForExistence(timeout: 30), app.debugDescription)
        let waits = NSPredicate { _, _ in self.chip("Main").label == "Main, 1 waiting" }
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: waits, object: nil)], timeout: 10)
        attach("waiting-elsewhere")
        element("debug.notification.open").tap()
        XCTAssertTrue(element("workspace.tabs").waitForExistence(timeout: 10), "the session didn't open")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(shows("session-row-asks"), "the list stayed on the other space")
        XCTAssertTrue(chip("Main").isSelected)
    }

    /// Beside its detail (regular width) a space brings back the session last open in it.
    func testBesideTheDetailASpaceBringsItsSessionBack() async throws {
        _ = try await open()
        create("Side")
        app.buttons["debug.sizeClass"].tap()
        XCTAssertTrue(chip("Main").waitForExistence(timeout: 10), app.debugDescription)
        chip("Main").tap()
        let session = "session-row-loose", workspace = element("workspace.tabs")
        XCTAssertTrue(shows(session))
        try XCTUnwrap(row(session)).tap()
        XCTAssertTrue(workspace.waitForExistence(timeout: 10), "the session didn't open")
        attach("beside-detail")
        chip("Side").tap()
        XCTAssertTrue(workspace.waitForNonExistence(timeout: 5), "an empty space shows another's session")
        chip("Main").tap()
        XCTAssertTrue(workspace.waitForExistence(timeout: 10), "Main didn't bring its session back")
    }

    /// The largest text: the chips and the forms keep their controls on screen and tappable.
    func testLargestTextSize() async throws {
        _ = try await open(textSize: "UICTContentSizeCategoryAccessibilityXXXL")
        attach("one-space-xxxl")
        create("Side")
        attach("chips-xxxl")
        chip("Main").tap()
        XCTAssertTrue(shows("project-header-loose"))
        XCTAssertGreaterThan(chip("Main").frame.height, 44, "the chip doesn't grow with the text")
        XCTAssertGreaterThanOrEqual(chip("Side").frame.width, 44)
        menu(on: chip("Main"), choose: "space-menu-remove")
        XCTAssertTrue(element("remove-space-summary").waitForExistence(timeout: 10))
        attach("remove-xxxl")
    }
}
