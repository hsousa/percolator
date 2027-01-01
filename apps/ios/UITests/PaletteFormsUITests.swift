import XCTest

/// The palette's form pages on iOS (#1084) against a fixture daemon: Rename from a sessions-list row's long-press menu,
/// Fork Session from the palette (the shown session's agent has a finished reply), Fork from Here on that reply, and Add
/// Project's folder browser.
final class PaletteFormsUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Opens the palette from the bottom bar and types `query`.
    private func openPalette(_ app: XCUIApplication, typing query: String) {
        let button = element(app, "shell.palette")
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.tap()
        let field = element(app, "palette-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.tap()
        field.typeText(query)
    }

    /// Replaces a form field's text with `text`.
    private func replace(_ field: XCUIElement, with text: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        if let current = field.value as? String, !current.isEmpty {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        field.typeText(text)
    }

    func testRenameFromTheRowMenu() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"]))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.press(forDuration: 1)
        let rename = app.buttons["Rename…"]
        XCTAssertTrue(rename.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Archive"].exists, "the row menu archives too")
        rename.tap()

        let name = element(app, "palette-form-field-name")
        XCTAssertTrue(name.waitForExistence(timeout: 10), "the row's Rename… didn't open the palette's page: \(app.debugDescription)")
        replace(name, with: "renamed")
        element(app, "palette-form-submit").tap()

        XCTAssertTrue(element(app, "palette").waitForNonExistence(timeout: 20), "the palette stayed: \(element(app, "palette-form-error").label)")
        XCTAssertTrue(element(app, "session-row-renamed").waitForExistence(timeout: 20), "the row wasn't renamed")
    }

    /// The home session's agent has run the text turn: its finished reply is a fork point.
    private func launchWithAReply() async throws -> XCUIApplication {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"], fakeClaudeTurn: .text))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-demo")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(reply(app).waitForExistence(timeout: 20), "no reply: \(app.debugDescription)")
        return app
    }

    /// The text turn's reply in the transcript (a drawn row: found, never hittable to XCUITest; touched by coordinate).
    private func reply(_ app: XCUIApplication) -> XCUIElement {
        app.collectionViews["transcript"].firstMatch.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Hello from Claude.'")).firstMatch
    }

    /// Same workspace, then the fork is shown.
    private func forkFromTheOpenPage(_ app: XCUIApplication) {
        let name = element(app, "palette-form-field-name")
        XCTAssertTrue(name.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(name.value as? String, "demo fork")
        let same = element(app, "palette-form-choice-workspace-same")
        if same.exists { same.tap() }
        element(app, "palette-form-submit").tap()
        XCTAssertTrue(element(app, "palette").waitForNonExistence(timeout: 20), "the palette stayed: \(element(app, "palette-form-error").label)")
        let detail = element(app, "session.detail")
        XCTAssertTrue(detail.waitForExistence(timeout: 20))
        XCTAssertTrue(waitForLabel(detail, "demo fork"), "the fork isn't shown: \(detail.label)")
    }

    /// The session's palette row lists Fork Session… once its agent was shown (warm: its reply is known).
    func testForkFromThePalette() async throws {
        let app = try await launchWithAReply()
        // Compact: back to the list, where the bottom bar's ⌕ is.
        app.navigationBars.buttons.firstMatch.tap()
        openPalette(app, typing: "demo")
        let row = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'palette-row-session:' AND label BEGINSWITH 'demo'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.press(forDuration: 1)
        let fork = app.buttons["Fork Session…"]
        XCTAssertTrue(fork.waitForExistence(timeout: 5), app.debugDescription)
        fork.tap()
        forkFromTheOpenPage(app)
    }

    /// The row menu's Fork… once the agent was shown (warm), as the palette's.
    func testForkFromTheRowMenu() async throws {
        let app = try await launchWithAReply()
        app.navigationBars.buttons.firstMatch.tap()
        let row = element(app, "session-row-demo")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.press(forDuration: 1)
        let fork = app.buttons["Fork…"]
        XCTAssertTrue(fork.waitForExistence(timeout: 5), app.debugDescription)
        fork.tap()
        forkFromTheOpenPage(app)
    }

    func testForkFromHereOnTheReply() async throws {
        let app = try await launchWithAReply()
        reply(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1)
        let fork = app.buttons["Fork from Here"]
        XCTAssertTrue(fork.waitForExistence(timeout: 5), app.debugDescription)
        fork.tap()
        forkFromTheOpenPage(app)
    }

    func testAddAProject() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"], folders: ["other"]))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "session-row-demo").waitForExistence(timeout: 30))
        openAddProject(app)
        XCTAssertFalse(element(app, "palette-add-project-space").exists, "one space offers a choice")
        element(app, "palette-add-project-row-other").tap()
        let add = element(app, "palette-add-project-add")
        XCTAssertTrue(waitForLabel(add, "other"), "Add reads \(add.label)")
        add.tap()

        XCTAssertTrue(element(app, "palette").waitForNonExistence(timeout: 20), "the palette stayed")
        // The added project is selected: its page (pushed at compact), then its header in the list.
        XCTAssertTrue(element(app, "project-page").waitForExistence(timeout: 20), app.debugDescription)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element(app, "project-header-Other").waitForExistence(timeout: 20), "the added project isn't listed")
    }

    /// The project lands in the space picked in the footer, not the shown one (#1725).
    func testAddAProjectToAnotherSpace() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"], folders: ["other"]))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "session-row-demo").waitForExistence(timeout: 30))
        app.buttons["host-button"].tap()
        XCTAssertTrue(app.buttons["host-new-space"].waitForExistence(timeout: 5))
        app.buttons["host-new-space"].tap()
        let name = app.textFields["space-name-field"]
        XCTAssertTrue(name.waitForExistence(timeout: 10), "no New Space form")
        name.tap()
        name.typeText("Side")
        app.buttons["space-form-save"].tap()
        XCTAssertTrue(app.buttons["space-chip-Side"].firstMatch.waitForExistence(timeout: 10), "no chip")

        openAddProject(app)
        let space = element(app, "palette-add-project-space")
        XCTAssertTrue(waitForValue(space, "Side"), "the shown space isn't preset: \(space.debugDescription)")
        space.tap()
        let main = app.buttons["Main"].firstMatch
        XCTAssertTrue(main.waitForExistence(timeout: 5), app.debugDescription)
        main.tap()
        XCTAssertTrue(waitForValue(space, "Main"), "the footer reads \(space.debugDescription)")
        let folder = element(app, "palette-add-project-row-other")
        XCTAssertTrue(folder.waitForExistence(timeout: 15))
        folder.tap()
        let add = element(app, "palette-add-project-add")
        XCTAssertTrue(waitForLabel(add, "other"), "Add reads \(add.label)")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "add-project-space"
        shot.lifetime = .keepAlways
        self.add(shot)
        add.tap()
        XCTAssertTrue(element(app, "project-page").waitForExistence(timeout: 20), app.debugDescription)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element(app, "project-header-Other").waitForExistence(timeout: 20), "the added project isn't listed")
        XCTAssertTrue(app.buttons["space-chip-Main"].firstMatch.isSelected, "Main isn't the shown space")
    }

    /// A folder above home is warned about as soon as it is picked, and Add stays on offer (#544).
    func testAddProjectWarnsAboutAFolderAboveHome() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"], folders: ["other"]))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "session-row-demo").waitForExistence(timeout: 30))
        openAddProject(app)
        let add = element(app, "palette-add-project-add")
        element(app, "palette-add-project-row-other").tap()
        XCTAssertTrue(waitForLabel(add, "other"), "Add reads \(add.label)")
        XCTAssertFalse(element(app, "palette-add-project-risk").exists, "an ordinary folder is warned about")
        element(app, "palette-add-project-crumb-/").tap()
        let users = element(app, "palette-add-project-row-Users")
        XCTAssertTrue(users.waitForExistence(timeout: 15), app.debugDescription)
        users.tap()
        XCTAssertTrue(waitForLabel(add, "Users"), "Add reads \(add.label)")
        let risk = element(app, "palette-add-project-risk")
        XCTAssertTrue(risk.waitForExistence(timeout: 5), "no warning for /Users")
        XCTAssertTrue(risk.label.contains("contains the home folder"), "it reads \(risk.label)")
        XCTAssertTrue(add.isEnabled, "the warning stops Add")
        XCTAssertTrue(users.isHittable, "the warning hides the row it is about")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "add-project-risk"
        shot.lifetime = .keepAlways
        self.add(shot)
    }

    /// The palette's Add Project step, in the newest project's folder, where `other` sits beside `demo`.
    private func openAddProject(_ app: XCUIApplication) {
        openPalette(app, typing: "Add Project")
        let row = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'palette-row-' AND label BEGINSWITH 'Add Project'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
        XCTAssertTrue(element(app, "palette-add-project-row-other").waitForExistence(timeout: 15), app.debugDescription)
    }

    private func waitForValue(_ element: XCUIElement, _ text: String) -> Bool {
        let predicate = NSPredicate(format: "value CONTAINS %@", text)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 10) == .completed
    }

    private func waitForLabel(_ element: XCUIElement, _ text: String) -> Bool {
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 20) == .completed
    }
}
