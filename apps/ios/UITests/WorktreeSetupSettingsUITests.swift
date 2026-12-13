import XCTest

/// The project settings page's Worktree Setup sections (#1375; Mac twin `WorktreeSetupSettingsUITests`): each field
/// writes its key into the project's `.percolator.local.json` and shows the value it wrote.
final class WorktreeSetupSettingsUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Scrolls the form until `target` can be tapped.
    private func reveal(_ app: XCUIApplication, _ target: XCUIElement) {
        for _ in 0 ..< 12 where !(target.exists && target.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(target.isHittable, "\(target) never came on screen: \(app.debugDescription)")
    }

    /// Types `text` into the field and commits it: with Return, or for a multiline field (Return is a newline there)
    /// with the keyboard's Done.
    private func type(_ app: XCUIApplication, _ text: String, into id: String, multiline: Bool = false) {
        let field = element(app, id)
        reveal(app, field)
        field.tap()
        guard multiline else {
            field.typeText(text + "\n")
            return
        }
        field.typeText(text)
        let done = app.buttons["worktree-setup-keyboard-done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), "no Done over the keyboard: \(app.debugDescription)")
        done.tap()
    }

    /// `worktrees.<table>` of the local file now; nil = absent (or no file).
    private func local(_ fixture: Fixture, _ table: String) async -> [String: Any]? {
        guard let text = try? await harness.readFile(fixture, project: "demo", path: ".percolator.local.json"),
              let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        else { return nil }
        return (json["worktrees"] as? [String: Any])?[table] as? [String: Any]
    }

    private func poll(_ what: String, _ check: () async -> Bool) async throws {
        var done = await check()
        for _ in 0 ..< 40 where !done {
            try await Task.sleep(for: .milliseconds(250))
            done = await check()
        }
        XCTAssertTrue(done, "\(what) never reached .percolator.local.json")
    }

    private func waitForValue(_ app: XCUIApplication, _ id: String, _ value: String) {
        let predicate = NSPredicate(format: "value == %@", value)
        let found = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element(app, id))], timeout: 10)
        XCTAssertEqual(found, .completed, "\(id) shows \"\(element(app, id).value as? String ?? "")\", not \"\(value)\"")
    }

    func testEachFieldWritesItsKeyAndShowsIt() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"]))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(hostStatus(app, containing: "Connected").waitForExistence(timeout: 30), app.debugDescription)
        let header = element(app, "project-header-demo")
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        header.press(forDuration: 1.2)
        let item = app.buttons["project-menu-settings"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
        item.tap()
        XCTAssertTrue(element(app, "project-settings").waitForExistence(timeout: 5), app.debugDescription)

        type(app, "make deps", into: "worktree-setup-command", multiline: true)
        try await poll("the setup command") { await self.local(fixture, "setup")?["command"] as? String == "make deps" }
        XCTAssertFalse(element(app, "worktree-setup-withheld-worktrees.setup.command").exists, "the person's own command shows as withheld")

        let wait = app.switches["worktree-setup-wait"].firstMatch
        reveal(app, wait)
        let knob = wait.switches.firstMatch
        (knob.exists ? knob : wait).tap()
        try await poll("wait") { await self.local(fixture, "setup")?["wait"] as? Bool == true }

        type(app, ".env, config/*.local", into: "worktree-setup-copy")
        try await poll("copy") { await self.local(fixture, "setup")?["copy"] as? [String] == [".env", "config/*.local"] }
        waitForValue(app, "worktree-setup-copy", ".env, config/*.local")

        type(app, "node_modules", into: "worktree-setup-link")
        try await poll("link") { await self.local(fixture, "setup")?["link"] as? [String] == ["node_modules"] }

        type(app, "make clean", into: "worktree-teardown-command", multiline: true)
        try await poll("the teardown command") { await self.local(fixture, "teardown")?["command"] as? String == "make clean" }

        // Shown again after leaving and coming back.
        app.buttons["settings.done"].tap()
        header.press(forDuration: 1.2)
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.tap()
        XCTAssertTrue(element(app, "project-settings").waitForExistence(timeout: 5))
        reveal(app, element(app, "worktree-setup-link"))
        waitForValue(app, "worktree-setup-link", "node_modules")
        waitForValue(app, "worktree-setup-command", "make deps")
    }
}
