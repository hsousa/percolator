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
        // At its end, so the caret is behind all of a long text.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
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

    /// A folder that isn't a repository offers the ones in it (#1727): all, then those left selected.
    func testAddTheRepositoriesInAFolder() async throws {
        let app = try await pickAFolderOfRepositories()
        let add = element(app, "palette-add-project-add")
        XCTAssertTrue(waitForLabel(add, "Add 3 Projects"), "Add reads \(add.label)")
        XCTAssertTrue(element(app, "palette-add-project-offer").label.contains("isn’t a repository"), app.debugDescription)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "add-project-offer"
        shot.lifetime = .keepAlways
        self.add(shot)
        app.switches["palette-add-project-offer-docs"].firstMatch.tap()
        XCTAssertTrue(waitForLabel(add, "Add 2 Projects"), "Add reads \(add.label)")
        add.tap()
        XCTAssertTrue(element(app, "palette").waitForNonExistence(timeout: 30), "the palette stayed")
        XCTAssertTrue(element(app, "project-page").waitForExistence(timeout: 20), app.debugDescription)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element(app, "project-header-Api").waitForExistence(timeout: 20), "api isn't listed")
        XCTAssertTrue(element(app, "project-header-Web").waitForExistence(timeout: 20), "web isn't listed")
        XCTAssertFalse(element(app, "project-header-Docs").exists, "docs was added")
    }

    /// Repositories with agent conversations are suggested (#1728): none preselected, only the picked ones are added.
    func testAddRepositoriesFromTheSuggestions() async throws {
        let folders = ["api", "docs", "web", "unused"]
        let fixture = try await startFixture(
            FixtureSpec(project: "demo", sessions: ["main"], folders: folders, usedFolders: ["api", "docs", "web"]))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "session-row-demo").waitForExistence(timeout: 30))
        openAddProject(app, beside: "unused")
        let place = element(app, "palette-add-project-used")
        XCTAssertTrue(place.waitForExistence(timeout: 20), "no suggestions in the places")
        place.tap()
        XCTAssertTrue(element(app, "palette-add-project-used-title").waitForExistence(timeout: 10), app.debugDescription)
        let add = element(app, "palette-add-project-add")
        XCTAssertFalse(add.isEnabled, "something is preselected: \(add.label)")
        XCTAssertTrue(suggestion(app, "api").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(suggestion(app, "unused").exists, "a repository without conversations is suggested")
        XCTAssertFalse(suggestion(app, "demo").exists, "a project is suggested")
        suggestion(app, "api").tap()
        suggestion(app, "web").tap()
        XCTAssertTrue(waitForLabel(add, "Add 2 Projects"), "Add reads \(add.label)")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "add-project-suggestions"
        shot.lifetime = .keepAlways
        self.add(shot)
        add.tap()
        XCTAssertTrue(element(app, "palette").waitForNonExistence(timeout: 30), "the palette stayed")
        XCTAssertTrue(element(app, "project-page").waitForExistence(timeout: 20), app.debugDescription)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element(app, "project-header-Api").waitForExistence(timeout: 20), "api isn't listed")
        XCTAssertTrue(element(app, "project-header-Web").waitForExistence(timeout: 20), "web isn't listed")
        XCTAssertFalse(element(app, "project-header-Docs").exists, "docs was added")
    }

    /// A suggestion's switch (ids hold canonical paths).
    private func suggestion(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        app.switches.matching(
            NSPredicate(format: "identifier BEGINSWITH 'palette-add-project-used-/' AND identifier ENDSWITH %@", "/" + name)).firstMatch
    }

    func testAddAllTheRepositoriesInAFolder() async throws {
        let app = try await pickAFolderOfRepositories()
        let add = element(app, "palette-add-project-add")
        XCTAssertTrue(waitForLabel(add, "Add 3 Projects"), "Add reads \(add.label)")
        add.tap()
        XCTAssertTrue(element(app, "palette").waitForNonExistence(timeout: 30), "the palette stayed")
        XCTAssertTrue(element(app, "project-page").waitForExistence(timeout: 20), app.debugDescription)
        app.navigationBars.buttons.firstMatch.tap()
        for name in ["Api", "Docs", "Web"] {
            XCTAssertTrue(element(app, "project-header-\(name)").waitForExistence(timeout: 20), "\(name) isn't listed")
        }
    }

    func testAddAFolderOfRepositoriesAsOneProject() async throws {
        let app = try await pickAFolderOfRepositories()
        let asOne = element(app, "palette-add-project-as-one")
        XCTAssertTrue(asOne.waitForExistence(timeout: 20), app.debugDescription)
        asOne.tap()
        XCTAssertTrue(element(app, "palette").waitForNonExistence(timeout: 30), "the palette stayed")
        XCTAssertTrue(element(app, "project-page").waitForExistence(timeout: 20), app.debugDescription)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element(app, "project-header-Shop").waitForExistence(timeout: 20), "the folder isn't listed")
        XCTAssertFalse(element(app, "project-header-Api").exists, "a repository was added too")
    }

    /// Add Project with `shop` picked, which holds `api`, `docs` and `web`.
    private func pickAFolderOfRepositories() async throws -> XCUIApplication {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"], folders: ["other", "shop/api", "shop/docs", "shop/web"]))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "session-row-demo").waitForExistence(timeout: 30))
        openAddProject(app)
        element(app, "palette-add-project-row-shop").tap()
        return app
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

    /// A repository is cloned beside the projects (#1726): its folder is taken there, so the location picker (#1725) makes
    /// another one, and the form comes back as it was.
    func testCloneARepositoryToAnotherLocation() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"], folders: ["other"]))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "session-row-demo").waitForExistence(timeout: 30))
        openAddProject(app)
        app.segmentedControls.firstMatch.buttons["Clone"].tap()
        let address = element(app, "palette-clone-address")
        replace(address, with: "https://git.test/acme/other")
        XCTAssertTrue(waitForLabel(element(app, "palette-clone-destination"), "already exists"), app.debugDescription)
        XCTAssertFalse(element(app, "palette-clone-start").isEnabled, "Clone is offered over a folder that isn't empty")

        element(app, "palette-clone-location").tap()
        let path = element(app, "location-picker-path")
        XCTAssertTrue(path.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(waitForValue(path, "repos"), "the picker opened at \(path.debugDescription)")
        XCTAssertTrue(waitForLabel(element(app, "location-picker-status"), "already exists"), app.debugDescription)
        XCTAssertFalse(element(app, "location-picker-choose").isEnabled, "a taken folder can be chosen")
        // Back changes nothing.
        app.navigationBars["Choose Location"].buttons.firstMatch.tap()
        XCTAssertTrue(path.waitForNonExistence(timeout: 10))
        XCTAssertEqual(address.value as? String, "https://git.test/acme/other", "the form lost its address")
        element(app, "palette-clone-location").tap()
        XCTAssertTrue(waitForValue(path, "repos"))
        let parent = try XCTUnwrap(path.value as? String)
        replace(path, with: parent + "/clones")
        XCTAssertTrue(waitForLabel(element(app, "location-picker-status"), "will be created"), app.debugDescription)
        element(app, "location-picker-choose").tap()
        XCTAssertTrue(path.waitForNonExistence(timeout: 10), "the picker stayed")
        XCTAssertTrue(waitForLabel(element(app, "palette-clone-destination"), "clones/other will be created"), app.debugDescription)
        XCTAssertFalse(app.keyboards.firstMatch.exists, "the keyboard is back over the Clone button")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "clone-form"
        shot.lifetime = .keepAlways
        self.add(shot)
        element(app, "palette-clone-start").tap()

        XCTAssertTrue(element(app, "palette").waitForNonExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(element(app, "project-page").waitForExistence(timeout: 20), app.debugDescription)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element(app, "project-header-Other").waitForExistence(timeout: 20), "the cloned project isn't listed")
    }

    /// A clone that fails says so in the form, and Back returns to it. (`repos/missing` itself would be the clone's own folder.)
    func testAFailedCloneSaysWhy() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"], folders: ["other"]))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "session-row-demo").waitForExistence(timeout: 30))
        openAddProject(app)
        app.segmentedControls.firstMatch.buttons["Clone"].tap()
        replace(element(app, "palette-clone-address"), with: "https://git.test/acme/nowhere/missing")
        let start = element(app, "palette-clone-start")
        XCTAssertTrue(waitForLabel(element(app, "palette-clone-destination"), "will be created"), app.debugDescription)
        start.tap()
        XCTAssertTrue(element(app, "palette-clone-failure").waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(element(app, "palette-clone-failure-leftover").label.contains("Nothing was left behind"))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "clone-failed"
        shot.lifetime = .keepAlways
        self.add(shot)
        element(app, "palette-clone-dismiss").tap()
        let address = element(app, "palette-clone-address")
        XCTAssertTrue(address.waitForExistence(timeout: 10), "Back didn't return to the form")
        XCTAssertEqual(address.value as? String, "https://git.test/acme/nowhere/missing")
    }

    /// New (#368): without a git identity (the fixture has none) nothing is created; without git the project is there, at the
    /// location the picker gave.
    func testCreateAProject() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"], folders: ["other"]))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "session-row-demo").waitForExistence(timeout: 30))
        openAddProject(app)
        app.segmentedControls.firstMatch.buttons["New"].tap()
        let name = element(app, "palette-new-name")
        replace(name, with: "moon-garden")
        XCTAssertTrue(waitForLabel(element(app, "palette-new-destination"), "moon-garden will be created"), app.debugDescription)
        element(app, "palette-new-location").tap()
        let path = element(app, "location-picker-path")
        XCTAssertTrue(path.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(waitForValue(path, "repos"))
        let parent = try XCTUnwrap(path.value as? String)
        replace(path, with: parent + "/made")
        XCTAssertTrue(waitForLabel(element(app, "location-picker-status"), "will be created"), app.debugDescription)
        element(app, "location-picker-choose").tap()
        XCTAssertTrue(path.waitForNonExistence(timeout: 10), "the picker stayed")
        XCTAssertTrue(waitForLabel(element(app, "palette-new-destination"), "made/moon-garden will be created"), app.debugDescription)
        XCTAssertFalse(app.keyboards.firstMatch.exists, "the keyboard is back over the Create button")
        let create = element(app, "palette-new-create")
        create.tap()
        XCTAssertTrue(waitForLabel(element(app, "palette-new-failure"), "Git doesn’t know who you are"), app.debugDescription)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "new-project-no-identity"
        shot.lifetime = .keepAlways
        self.add(shot)
        app.switches["palette-new-git"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertTrue(element(app, "palette-new-failure").waitForNonExistence(timeout: 10), "git is still on")
        create.tap()
        XCTAssertTrue(element(app, "palette").waitForNonExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(element(app, "project-page").waitForExistence(timeout: 20), app.debugDescription)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element(app, "project-header-moon-garden").waitForExistence(timeout: 20), "the new project isn't listed")
    }

    /// The palette's Add Project step, in the newest project's folder, where `sibling` sits beside `demo`.
    private func openAddProject(_ app: XCUIApplication, beside sibling: String = "other") {
        openPalette(app, typing: "Add Project")
        let row = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'palette-row-' AND label BEGINSWITH 'Add Project'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
        XCTAssertTrue(element(app, "palette-add-project-row-\(sibling)").waitForExistence(timeout: 15), app.debugDescription)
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
