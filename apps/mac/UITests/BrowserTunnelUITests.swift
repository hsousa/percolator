import PercolatorProtocol
import XCTest

/// A remote host's browser tab loads that host's localhost through the tunnel (#259). The fixture server lives in this
/// test process and echoes the `Host` header it was reached with: through the tunnel that is the app's local forward
/// port, never the port in the URL the tab shows and the daemon stores. Runs in the VM lane (`scripts/test.sh --ui`).
final class BrowserTunnelUITests: PercolatorUITestCase {
    nonisolated private static let hostName = "Studio"
    private var remote: TestDaemon!

    override func setUp() async throws {
        try await super.setUp()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        remote = try await startRemoteDaemon()
        // The first name is the project's home (no sidebar row); `remote-main` is the worktree session the test opens.
        _ = try await remote.seed(projectName: "remote", sessions: ["home", "remote-main"])
    }

    // MARK: Helpers (as `HostsUITests`)

    /// File > Add Host… (⇧⌘H).
    private func openAddHostFromMenu() {
        app.menuBars.menuBarItems["File"].click()
        let item = app.menuItems["Add Host…"]
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.click()
    }

    /// Fills the Add Host sheet and connects, returning the pairing code it shows.
    private func submitAddHost(name: String = hostName) -> String {
        let nameField = element("add-host-name")
        XCTAssertTrue(nameField.waitForExistence(timeout: 10))
        nameField.click()
        nameField.typeText(name)
        let urlField = element("add-host-url")
        urlField.click()
        urlField.typeText(remote.remoteURL.absoluteString)
        element("add-host-connect").click()
        let code = element("add-host-code")
        XCTAssertTrue(code.waitForExistence(timeout: 20), "the sheet never showed a pairing code")
        return (code.value as? String) ?? code.label
    }

    /// Adds `remote` from File > Add Host… and approves it there: the sheet closes and the window shows the new host.
    private func addAndPairRemote() async throws {
        openAddHostFromMenu()
        let shown = submitAddHost()
        let info = try await remote.approveNextPairing()
        XCTAssertEqual(shown, info.code, "the sheet's code isn't the one the host shows")
        XCTAssertTrue(element("add-host-code").waitForNonExistence(timeout: 20), "the sheet didn't close once paired")
        XCTAssertTrue(homeHeader("remote").waitForExistence(timeout: 20))
    }

    // MARK: Tests

    func testARemoteTabLoadsThroughTheForwardShowsTheHostChipAndABannerWhenTheHostDrops() async throws {
        let server = try FixtureHTTPServer(page: { host in
            "<!doctype html><html><head><title>Host \(host)</title></head><body>tunnel fixture</body></html>"
        })
        try await server.start()
        addTeardownBlock { server.stop() }
        launchApp()
        XCTAssertTrue(homeHeader().waitForExistence(timeout: 20))
        try await addAndPairRemote()
        XCTAssertTrue(element("session-row-remote-main").waitForExistence(timeout: 20))
        element("session-row-remote-main").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))

        element("toolbar-add").click()
        XCTAssertTrue(element("add-browser").waitForExistence(timeout: 5), "the Add menu didn't open")
        element("add-browser").click()
        let field = element("browser-url-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let chip = element("browser-host-chip")
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "a remote tab shows its host")
        // A plain `Text` exposes its string as `value` (its `label` can read empty).
        let chipText = (chip.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? chip.label
        XCTAssertEqual(chipText, Self.hostName)
        let focused = NSPredicate { object, _ in
            (object as? XCUIElement)?.value(forKey: "hasKeyboardFocus") as? Bool == true
        }
        let focusExpectation = XCTNSPredicateExpectation(predicate: focused, object: field)
        XCTAssertEqual(XCTWaiter().wait(for: [focusExpectation], timeout: 5), .completed, "a new tab's address field has keyboard focus")
        let original = "http://localhost:\(server.port)/"
        field.typeText(original + "\r")

        // Loaded through the forward: the page saw the forward's port in its Host header, not the URL's.
        let tab = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "tab-browser:")).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        // The tab title is a static text whose string is its `value` (its `label` reads empty).
        let titled = NSPredicate(format: "value BEGINSWITH 'Host localhost:' AND NOT (value ENDSWITH %@)", ":\(server.port)")
        XCTAssertTrue(tab.staticTexts.matching(titled).firstMatch.waitForExistence(timeout: 30), "the page loaded through the forward")
        // The daemon (and the field) keep the original URL.
        let stored = try await remote.poll("the remote daemon keeps the original URL", timeout: .seconds(15)) {
            try await self.remote.sessions().first { $0.name == "remote-main" }?.browserTabs?.first { $0.title?.hasPrefix("Host localhost:") == true }
        }
        XCTAssertEqual(stored.url, original)
        XCTAssertFalse(stored.title?.hasSuffix(":\(server.port)") ?? true, "the page never saw the remote port")
        XCTAssertEqual(field.value as? String, original)
        XCTAssertFalse(element("browser-offline-banner").exists)

        // The host drops: a banner sits over the page; the host state page does not replace it.
        remote.kill()
        XCTAssertTrue(element("browser-offline-banner").waitForExistence(timeout: 30))
        XCTAssertFalse(element("host-state").exists, "the page stays up while its host reconnects")
        XCTAssertTrue(field.exists, "the tab's toolbar is still shown")

        // The host is back: the banner goes and a reload works (the forward kept its listener).
        try await remote.start()
        try await remote.waitUntilListening()
        XCTAssertTrue(element("browser-offline-banner").waitForNonExistence(timeout: 60))
        let before = server.requests
        element("browser-reload").click()
        XCTAssertTrue(tab.staticTexts.matching(titled).firstMatch.waitForExistence(timeout: 30), "the reload loads through the same forward")
        let reloaded = expectation(for: NSPredicate { _, _ in server.requests > before }, evaluatedWith: nil)
        await fulfillment(of: [reloaded], timeout: 30)
    }
}
