import XCTest

/// Organizing the sessions list (#509) against a fixture daemon: groups made, renamed and deleted from the long-press
/// menus, a project moved into a group, projects and sessions reordered by long-press drag, and drag turned off under
/// the recent-activity sort. Every change goes through the daemon (`sidebar.apply`): the list only follows its event.
final class SidebarOrganizeUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Group Work [alpha, beta], then loose `loose` with its home and `fix`.
    private func launchOrganizing() async throws -> XCUIApplication {
        let fixture = try await startFixture(FixtureSpec(
            project: "loose", sessions: ["main", "fix"], group: .init(name: "Work", projects: ["alpha", "beta"])))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "group-header-Work").waitForExistence(timeout: 30))
        XCTAssertTrue(element(app, "session-row-fix").waitForExistence(timeout: 10))
        return app
    }

    /// Long-presses `target` until its menu shows, then taps the item `id` (or titled `title`).
    private func menu(_ app: XCUIApplication, on target: XCUIElement, choose item: String) {
        target.press(forDuration: 1.2)
        let byID = app.buttons[item]
        XCTAssertTrue(byID.waitForExistence(timeout: 5), "no \(item) in the long-press menu")
        byID.tap()
    }

    private func isAbove(_ upper: XCUIElement, _ lower: XCUIElement) -> Bool {
        upper.frame.midY < lower.frame.midY
    }

    /// Long-press drag of `source` to the top quarter of `target` (the slot right before it).
    private func drag(_ source: XCUIElement, toTopOf target: XCUIElement) {
        let start = source.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        let end = target.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.15))
        start.press(forDuration: 1.5, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 1.0)
    }

    func testCreateRenameAndDeleteAGroupAndMoveAProjectIntoIt() async throws {
        let app = try await launchOrganizing()
        let loose = element(app, "project-header-loose")

        // New Group… from the project's Move to Group: the group holds the project.
        menu(app, on: loose, choose: "project-menu-move-to-group")
        let newGroup = app.buttons["New Group…"]
        XCTAssertTrue(newGroup.waitForExistence(timeout: 5), "no New Group… in Move to Group")
        newGroup.tap()
        let field = app.textFields["group-name-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the New Group sheet didn't open")
        XCTAssertFalse(app.buttons["group-name-create"].isEnabled, "an empty name can be created")
        field.typeText("work")
        XCTAssertTrue(element(app, "group-name-problem").waitForExistence(timeout: 5), "a duplicate name isn't refused")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "Side")
        app.buttons["group-name-create"].tap()
        let side = element(app, "group-header-Side")
        XCTAssertTrue(side.waitForExistence(timeout: 10), "the group wasn't made")
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "the sheet stayed")
        XCTAssertTrue(isAbove(side, loose), "the project isn't in the new group")

        // Rename from the group header's menu.
        menu(app, on: side, choose: "group-menu-rename")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the Rename Group sheet didn't open")
        XCTAssertEqual(field.value as? String, "Side")
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "Hobby")
        app.buttons["group-name-create"].tap()
        let hobby = element(app, "group-header-Hobby")
        XCTAssertTrue(hobby.waitForExistence(timeout: 10), "the group wasn't renamed")

        // Move to Group ▸ Hobby: alpha leaves Work for Hobby.
        let alpha = element(app, "project-header-alpha")
        menu(app, on: alpha, choose: "project-menu-move-to-group")
        // The menu's own item: the group header (in the list) carries the same title.
        let target = app.collectionViews.matching(NSPredicate(format: "identifier != 'sessions.list'")).buttons["Hobby"].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 5), "Move to Group doesn't list Hobby")
        target.tap()
        let moved = NSPredicate { _, _ in self.isAbove(hobby, alpha) }
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: moved, object: nil)], timeout: 10)

        // Delete Group: the projects stay, loose.
        menu(app, on: hobby, choose: "group-menu-delete")
        XCTAssertTrue(hobby.waitForNonExistence(timeout: 10), "the group wasn't deleted")
        XCTAssertTrue(alpha.exists && loose.exists, "deleting the group removed its projects")
    }

    func testDraggingReordersTwoProjects() async throws {
        let app = try await launchOrganizing()
        let alpha = element(app, "project-header-alpha"), beta = element(app, "project-header-beta")
        XCTAssertTrue(isAbove(alpha, beta))
        drag(beta, toTopOf: alpha)
        let reordered = NSPredicate { _, _ in self.isAbove(beta, alpha) }
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: reordered, object: nil)], timeout: 10)
        XCTAssertTrue(isAbove(element(app, "group-header-Work"), beta), "the project left its group")
    }

    /// Session rows reorder through their long-press menu (#509: their drag is a follow-up).
    func testMoveUpReordersSessions() async throws {
        let app = try await launchOrganizing()
        let home = element(app, "session-row-loose"), fix = element(app, "session-row-fix")
        XCTAssertTrue(isAbove(home, fix))
        menu(app, on: home, choose: "session-menu-move-down")
        let reordered = NSPredicate { _, _ in self.isAbove(fix, home) }
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: reordered, object: nil)], timeout: 10)
        // Now first: Move Up is gone, Move Down offered.
        fix.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["session-menu-move-down"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["session-menu-move-up"].exists, "the first session offers Move Up")
    }

    /// Under a sort that isn't Manual the long-press menus say why nothing moves (#509): Recent Activity offers sessions
    /// no Move Up / Down, Alphabetical drags no project (the system lift never starts: `moveDisabled`).
    func testMovingIsOffUnderANonManualSort() async throws {
        let app = try await launchOrganizing()
        let sort = app.buttons["sidebar-sort-menu"]
        func choose(_ title: String) async {
            XCTAssertTrue(sort.waitForExistence(timeout: 5))
            sort.tap()
            let item = app.buttons[title].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5), "no \(title) in the sort menu")
            item.tap()
            let sorted = NSPredicate { _, _ in sort.label.contains("sorted") }
            await fulfillment(of: [XCTNSPredicateExpectation(predicate: sorted, object: nil)], timeout: 10)
        }
        func says(_ wording: String, on row: XCUIElement) {
            row.press(forDuration: 1.2)
            let why = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", wording)).firstMatch
            XCTAssertTrue(why.waitForExistence(timeout: 5), "the menu doesn't say \(wording)")
            XCTAssertFalse(app.buttons["session-menu-move-up"].exists || app.buttons["session-menu-move-down"].exists, "a move is offered")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
            XCTAssertTrue(why.waitForNonExistence(timeout: 5), "the menu stayed")
        }

        await choose("Recent Activity")
        says("sorted by recent activity", on: element(app, "session-row-fix"))

        await choose("Alphabetical")
        let alpha = element(app, "project-header-alpha"), beta = element(app, "project-header-beta")
        says("sorted alphabetically", on: beta)
        drag(beta, toTopOf: alpha)
        XCTAssertTrue(beta.waitForExistence(timeout: 5))
        XCTAssertTrue(isAbove(alpha, beta), "a project moved under the alphabetical sort")
    }
}
