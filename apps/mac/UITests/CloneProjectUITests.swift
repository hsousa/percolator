import PercolatorProtocol
import XCTest

/// Add Project's Clone (#1726) and the location picker it opens (#1725): the daemon clones from local repositories
/// (`TestDaemon.serveClones`), never the network.
final class CloneProjectUITests: PercolatorUITestCase {
    /// Opens Add Project on Clone with `address` typed.
    private func openClone(_ address: String) {
        element("sidebar-add-menu").click()
        let item = element("sidebar-add-project")
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no Project… in the Add menu")
        item.click()
        let tab = app.radioButtons["Clone"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "no Clone in Add Project")
        tab.click()
        XCTAssertTrue(tab.isSelected || tab.value as? Int == 1, "Clone isn't shown as picked: \(tab.debugDescription)")
        let field = element("palette-clone-address")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Clone shows no address field")
        field.click()
        field.typeText(address)
    }

    /// Waits for `id` to read `text`, as its label or value.
    private func waitFor(_ id: String, reading text: String, timeout: TimeInterval = 10) {
        let element = element(id)
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout)
        XCTAssertEqual(result, .completed, "\(id) doesn't read \(text): \(element.exists ? element.debugDescription : "missing")")
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func serveRepos() throws {
        try daemon.serveClones(["https://git.test/acme/": "file://\(daemon.home.path)/repos/"])
    }

    /// A taken folder is refused with its reason; the picker takes a typed path that doesn't exist, and Back keeps the form.
    func testClonesToALocationChosenInThePicker() async throws {
        _ = try await daemon.seed(projectName: "demo")
        try daemon.makeRepository(named: "other")
        try serveRepos()
        launchApp()
        openClone("https://git.test/acme/other")
        waitFor("palette-clone-destination", reading: "already exists")
        XCTAssertFalse(element("palette-clone-start").isEnabled, "Clone is offered over a folder that isn't empty")

        element("palette-clone-location").click()
        let path = element("location-picker-path")
        XCTAssertTrue(path.waitForExistence(timeout: 10), "the location picker didn't open")
        waitFor("location-picker-path", reading: "repos")
        waitFor("location-picker-status", reading: "already exists")
        XCTAssertFalse(element("location-picker-choose").isEnabled, "a taken folder can be chosen")
        // Back changes nothing.
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("location-picker-path")
        waitFor("palette-clone-address", reading: "https://git.test/acme/other")

        element("palette-clone-location").click()
        XCTAssertTrue(path.waitForExistence(timeout: 10))
        waitFor("location-picker-path", reading: "repos")
        path.click()
        app.typeKey("a", modifierFlags: .command)
        path.typeText(daemon.home.path + "/clones")
        waitFor("location-picker-status", reading: "will be created")
        capture("location-picker")
        element("location-picker-choose").click()
        waitUntilGone("location-picker-path")
        waitFor("palette-clone-destination", reading: "clones/other will be created")
        waitFor("palette-clone-address", reading: "https://git.test/acme/other")
        capture("clone-form")
        element("palette-clone-start").click()

        XCTAssertTrue(element("project-header-Other").waitForExistence(timeout: 20), "the cloned project isn't in the sidebar")
        waitUntilGone("palette-clone-address")
        waitForWindowTitle("Other")
        XCTAssertTrue(FileManager.default.fileExists(atPath: daemon.home.appending(path: "clones/other/README.md").path))
    }

    /// A parent picked in the browser, by key.
    func testAParentIsPickedInTheBrowser() async throws {
        _ = try await daemon.seed(projectName: "demo")
        let source = try daemon.makeRepository(named: "other")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent().appending(path: "aaa"), withIntermediateDirectories: true)
        try serveRepos()
        launchApp()
        openClone("https://git.test/acme/other")
        element("palette-clone-location").click()
        let row = element("location-picker-row-aaa")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the picker doesn't list the folder's folders")
        row.click()
        waitFor("location-picker-status", reading: "aaa/other will be created")
        app.typeKey(.return, modifierFlags: [])
        waitFor("palette-clone-destination", reading: "aaa/other will be created")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(element("project-header-Other").waitForExistence(timeout: 20), "↵ didn't clone")
    }

    /// The host asks to sign in: the form says what to run on this Mac, and nothing stays behind (#1726).
    func testARefusedSignInSaysWhatToRun() async throws {
        _ = try await daemon.seed(projectName: "demo")
        let server = try FixtureHTTPServer(status: "401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"git\"") { _ in "" }
        try await server.start()
        defer { server.stop() }
        try daemon.serveClones(["https://github.com/": server.url])
        launchApp()
        openClone("acme/private")
        waitFor("palette-clone-destination", reading: "will be created")
        element("palette-clone-start").click()
        waitFor("palette-clone-failure", reading: "acme/private", timeout: 20)
        waitFor("palette-clone-failure-commands", reading: "gh auth setup-git")
        waitFor("palette-clone-failure-leftover", reading: "Nothing was left behind")
        XCTAssertFalse(FileManager.default.fileExists(atPath: daemon.home.appending(path: "repos/private").path))
        capture("clone-failed")
        // The failure waits for the person, also in a palette opened again.
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("palette-clone-failure")
        element("sidebar-add-menu").click()
        element("sidebar-add-project").click()
        XCTAssertTrue(app.radioButtons["Clone"].firstMatch.waitForExistence(timeout: 10))
        app.radioButtons["Clone"].firstMatch.click()
        XCTAssertTrue(element("palette-clone-failure").waitForExistence(timeout: 10), "the failure is gone")
        element("palette-clone-dismiss").click()
        waitFor("palette-clone-address", reading: "https://github.com/acme/private")
    }
}
