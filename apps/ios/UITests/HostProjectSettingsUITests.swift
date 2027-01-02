import XCTest

/// Host and project settings pages (#1099) against a fixture daemon: Settings ▸ Hosts lists the paired host, its page
/// shows the connection and the host's projects, a project opens its settings page (from the host page, the project
/// header's menu and the project page's gear), and Unpair asks, then forgets the host.
final class HostProjectSettingsUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func prefixed(_ app: XCUIApplication, _ prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }

    /// Unpair sits below the feature sections (#1324): a lazy form has it only once scrolled to.
    private func scrollTo(_ app: XCUIApplication, _ target: XCUIElement) {
        for _ in 0 ..< 12 where !(target.exists && target.isHittable) { app.swipeUp() }
    }

    private func expect(_ app: XCUIApplication, _ id: String, contains text: String) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: element(app, id))
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 10), .completed, "\(id) doesn't say \(text)")
    }

    private func launch() async throws -> XCUIApplication {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"]))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(hostStatus(app, containing: "Connected").waitForExistence(timeout: 30), app.debugDescription)
        return app
    }

    func testHostPageShowsTheConnectionAndOpensAProjectsSettings() async throws {
        let app = try await launch()
        app.buttons["shell.settings"].tap()
        let row = prefixed(app, "settings.host-")
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(row.label.contains("Connected"), "the row doesn't say the host's state: \(row.label)")
        row.tap()

        XCTAssertTrue(element(app, "host-settings").waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(element(app, "host-settings-status").label, "Connected")
        XCTAssertTrue(element(app, "host-settings-route").exists)
        scrollTo(app, element(app, "host-settings-unpair"))
        XCTAssertTrue(element(app, "host-settings-unpair").exists)
        for _ in 0 ..< 12 where !element(app, "host-settings-project-demo").isHittable { app.swipeDown() }

        element(app, "host-settings-project-demo").tap()
        XCTAssertTrue(element(app, "project-settings").waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(element(app, "project-settings-location").exists)
        // Back lands on the host page.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(element(app, "host-settings").waitForExistence(timeout: 5))
    }

    func testTheProjectHeaderMenuAndPageOpenItsSettings() async throws {
        let app = try await launch()
        let header = element(app, "project-header-demo")
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        header.press(forDuration: 1.2)
        let item = app.buttons["project-menu-settings"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
        item.tap()
        XCTAssertTrue(element(app, "project-settings").waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["settings.done"].tap()
        XCTAssertTrue(element(app, "project-settings").waitForNonExistence(timeout: 5))

        // The project page's gear opens the same page.
        header.tap()
        XCTAssertTrue(element(app, "project-page").waitForExistence(timeout: 10))
        app.buttons["project-page-settings"].tap()
        XCTAssertTrue(element(app, "project-settings").waitForExistence(timeout: 5), app.debugDescription)
    }

    /// #1583: a project's name, colour and icon, from its settings page; each choice is sent at once.
    func testTheProjectEditorChangesTheNameColorAndIcon() async throws {
        let app = try await launch()
        let header = element(app, "project-header-demo")
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        header.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["project-menu-settings"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["project-menu-settings"].tap()
        let edit = element(app, "project-settings-edit")
        XCTAssertTrue(edit.waitForExistence(timeout: 5), app.debugDescription)
        // #1729: where the name and icon come from.
        XCTAssertTrue(edit.label.contains("Name: "), "the row doesn't say where the name comes from: \(edit.label)")
        edit.tap()
        XCTAssertTrue(element(app, "project-editor").waitForExistence(timeout: 5), app.debugDescription)

        let blue = app.buttons["color-#1C7ED6"]
        blue.tap()
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: blue)], timeout: 10), .completed)

        app.segmentedControls["icon-picker-tabs"].buttons["Emoji"].tap()
        let search = app.textFields["icon-picker-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("rocket")
        let rocket = app.buttons["icon-picker-emoji-🚀"]
        XCTAssertTrue(rocket.waitForExistence(timeout: 5), app.debugDescription)
        rocket.tap()
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: rocket)], timeout: 10), .completed)
        // The search scrolled the first row away: a lazy form has it only once scrolled to.
        let name = app.textFields["project-name-field"]
        for _ in 0 ..< 6 where !(name.exists && name.isHittable) { app.swipeDown() }
        let tile = NSPredicate(format: "value == %@", "emoji:🚀")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: tile, object: element(app, "project-editor-tile"))], timeout: 10), .completed)

        name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "renamed\n")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "project-editor"
        shot.lifetime = .keepAlways
        add(shot)
        // #1729: both are the person's now, and the icon goes back to automatic.
        expect(app, "project-name-source", contains: "Set by you")
        let automatic = app.buttons["project-icon-automatic"]
        for _ in 0 ..< 6 where !(automatic.exists && automatic.isHittable) { app.swipeUp() }
        expect(app, "project-icon-source", contains: "Set by you")
        automatic.tap()
        expect(app, "project-icon-source", contains: "Automatic")
        XCTAssertTrue(automatic.waitForNonExistence(timeout: 5), "an automatic icon still offers Use Automatic")
        app.buttons["settings.done"].tap()
        XCTAssertTrue(element(app, "project-header-renamed").waitForExistence(timeout: 10), app.debugDescription)
    }

    func testUnpairAsksThenForgetsTheHost() async throws {
        let app = try await launch()
        app.buttons["shell.settings"].tap()
        let row = prefixed(app, "settings.host-")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(element(app, "host-settings").waitForExistence(timeout: 5))
        let unpair = element(app, "host-settings-unpair")
        scrollTo(app, unpair)
        XCTAssertTrue(unpair.waitForExistence(timeout: 5))
        unpair.tap()
        let confirm = app.alerts.buttons["Unpair"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), app.debugDescription)
        confirm.tap()
        XCTAssertTrue(element(app, "host-settings").waitForNonExistence(timeout: 10), "the page stayed after unpairing")
        XCTAssertFalse(prefixed(app, "settings.host-").exists, "the host is still listed")
    }
}
