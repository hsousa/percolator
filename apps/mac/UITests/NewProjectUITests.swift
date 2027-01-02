import PercolatorProtocol
import XCTest

/// Add Project's New (#368): the daemon's git reads `TestDaemon.setGitIdentity`'s config, never the person's.
final class NewProjectUITests: PercolatorUITestCase {
    /// Opens Add Project on New with `name` typed.
    private func openNew(_ name: String) {
        element("sidebar-add-menu").click()
        let item = element("sidebar-add-project")
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no Project… in the Add menu")
        item.click()
        let tab = app.radioButtons["New"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "no New in Add Project")
        tab.click()
        let field = element("palette-new-name")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "New shows no name field")
        field.click()
        field.typeText(name)
    }

    private func waitFor(_ id: String, reading text: String) {
        let element = element(id)
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 10)
        XCTAssertEqual(result, .completed, "\(id) doesn't read \(text): \(element.exists ? element.debugDescription : "missing")")
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// The location comes from the picker; the project is shown under the name typed.
    func testCreatesAProjectAtAChosenLocation() async throws {
        _ = try await daemon.seed(projectName: "demo")
        try daemon.setGitIdentity()
        launchApp()
        openNew("moon-garden")
        waitFor("palette-new-destination", reading: "moon-garden will be created")
        element("palette-new-location").click()
        let path = element("location-picker-path")
        XCTAssertTrue(path.waitForExistence(timeout: 10), "the location picker didn't open")
        waitFor("location-picker-path", reading: "repos")
        path.click()
        app.typeKey("a", modifierFlags: .command)
        path.typeText(daemon.home.path + "/made")
        waitFor("location-picker-status", reading: "will be created")
        element("location-picker-choose").click()
        waitUntilGone("location-picker-path")
        waitFor("palette-new-destination", reading: "made/moon-garden will be created")
        waitFor("palette-new-name", reading: "moon-garden")
        capture("new-project")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(element("project-header-moon-garden").waitForExistence(timeout: 20), "the new project isn't in the sidebar")
        waitUntilGone("palette-new-name")
        waitForWindowTitle("moon-garden")
        XCTAssertTrue(FileManager.default.fileExists(atPath: daemon.home.appending(path: "made/moon-garden/.git").path))
    }

    /// Nothing is created without a git identity; turning git off goes on.
    func testWithoutAGitIdentityItSaysSo() async throws {
        _ = try await daemon.seed(projectName: "demo")
        launchApp()
        openNew("moon-garden")
        waitFor("palette-new-destination", reading: "will be created")
        element("palette-new-create").click()
        waitFor("palette-new-failure", reading: "Git doesn’t know who you are")
        let folder = daemon.home.appending(path: "repos/moon-garden").path
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder))
        capture("new-project-no-identity")
        element("palette-new-git").click()
        waitUntilGone("palette-new-failure")
        waitFor("palette-new-git-note", reading: "Without git")
        element("palette-new-create").click()
        XCTAssertTrue(element("project-header-moon-garden").waitForExistence(timeout: 20), "the new project isn't in the sidebar")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder + "/.git"))
    }
}
