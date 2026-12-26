import PercolatorClient
import PercolatorProtocol
import XCTest

/// Remote hosts against a second harness daemon (`remote`, remote access on a loopback port), standing in for another
/// Mac. The app runs against `daemon` (This Mac) and adds `remote` through the real WebSocket + Noise + pairing path;
/// the harness approves or denies on `remote` as the person on that Mac would.
final class HostsUITests: PercolatorUITestCase {
    nonisolated private static let hostName = "Studio"
    private var remote: TestDaemon!

    override func setUp() async throws {
        try await super.setUp()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        remote = try await startRemoteDaemon()
        _ = try await remote.seed(projectName: "remote", sessions: ["remote-main"])
    }

    // MARK: Helpers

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
        XCTAssertTrue(projectHeader("remote").waitForExistence(timeout: 20))
    }

    private func chooseHost(_ name: String) {
        let button = element("host-button")
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.click()
        XCTAssertTrue(element("host-popover").waitForExistence(timeout: 5))
        let row = element("host-row-\(name)")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.click()
    }

    // MARK: Tests

    func testAddHostPairsAndShowsRemoteSessions() async throws {
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        assertOnlyThisMacInHostPopover("one host: the menu lists only This Mac")

        try await addAndPairRemote()
        XCTAssertEqual(hostPopoverRows().keys.sorted(), [Self.hostName, "This Mac"].sorted())
        XCTAssertFalse(projectHeader().exists, "the window shows the remote host's projects only")
    }

    func testPopoverSwitchesBetweenHosts() async throws {
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        try await addAndPairRemote()

        chooseHost("This Mac")
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 10))
        XCTAssertTrue(projectHeader("remote").waitForNonExistence(timeout: 10))

        chooseHost(Self.hostName)
        XCTAssertTrue(projectHeader("remote").waitForExistence(timeout: 10))
        XCTAssertTrue(projectHeader().waitForNonExistence(timeout: 10))
    }

    func testOfflineHostShowsStateView() async throws {
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        try await addAndPairRemote()

        remote.kill()
        XCTAssertTrue(element("host-state").waitForExistence(timeout: 20))
        XCTAssertTrue(element("host-state-sidebar").exists, "the sidebar shows the state, not stale sessions")
        XCTAssertFalse(projectHeader("remote").exists)
        let retry = app.buttons["host-state-retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))

        try await remote.start()
        try await remote.waitUntilListening()
        // The store's own backoff may get there first; Retry is only clicked while it is still offered.
        if retry.exists { retry.click() }
        XCTAssertTrue(element("host-state").waitForNonExistence(timeout: 30))
        XCTAssertTrue(projectHeader("remote").waitForExistence(timeout: 20))
    }

    func testDeniedPairingShowsFailure() async throws {
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        openAddHostFromMenu()
        _ = submitAddHost()
        try await remote.denyNextPairing()

        let error = element("add-host-error")
        XCTAssertTrue(error.waitForExistence(timeout: 20))
        let declined = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS 'declined' OR value CONTAINS 'declined'"), object: error
        )
        XCTAssertEqual(XCTWaiter().wait(for: [declined], timeout: 10), .completed)
        element("add-host-cancel").click()
        XCTAssertTrue(element("add-host-name").waitForNonExistence(timeout: 10))
        XCTAssertTrue(hostPopoverListsOnlyThisMac(), "the refused host was removed again")

        openSettings(tab: "Hosts", pane: "hosts-pane")
        XCTAssertTrue(element("hosts-empty").waitForExistence(timeout: 10))
        XCTAssertFalse(element("hosts-row-\(Self.hostName)").exists)
    }

    func testSettingsAddHostWorksWithSingleHost() async throws {
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        assertOnlyThisMacInHostPopover()

        openSettings(tab: "Hosts", pane: "hosts-pane")
        XCTAssertTrue(element("hosts-empty").waitForExistence(timeout: 10))
        app.buttons["hosts-add"].click()
        let shown = submitAddHost()
        let info = try await remote.approveNextPairing()
        XCTAssertEqual(shown, info.code)
        XCTAssertTrue(element("add-host-code").waitForNonExistence(timeout: 20))
        let row = element("hosts-row-\(Self.hostName)")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let connected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS 'Connected' OR value CONTAINS 'Connected'"), object: row
        )
        XCTAssertEqual(XCTWaiter().wait(for: [connected], timeout: 20), .completed)
        let devices = try await remote.pairedDevices()
        XCTAssertEqual(devices.count, 1)
    }

    func testTheHostMenuOpensAddHostAndHostSettings() async throws {
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        XCTAssertLessThan(element("host-button").frame.maxY, projectHeader().frame.minY, "the host isn't above the list")

        chooseFromHostMenu("host-add")
        XCTAssertTrue(element("add-host-name").waitForExistence(timeout: 10), "Add Host… opened no sheet")
        element("add-host-cancel").click()
        XCTAssertTrue(element("add-host-name").waitForNonExistence(timeout: 10))

        // A row lights up under the pointer, on its empty side too.
        element("host-button").click()
        let row = element("host-settings")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        element("host-manage").coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).hover()
        let unlit = row.screenshot().pngRepresentation
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).hover()
        let lit = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in row.screenshot().pngRepresentation != unlit }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [lit], timeout: 5), .completed, "the row under the pointer isn't lit")
        let shot = XCTAttachment(screenshot: app.popovers.firstMatch.screenshot())
        shot.name = "host-menu-hover"
        shot.lifetime = .keepAlways
        add(shot)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element("host-popover").waitForNonExistence(timeout: 5))

        // The shown host's settings (#308): Accounts, picker on This Mac.
        chooseFromHostMenu("host-settings")
        XCTAssertTrue(element("accounts-pane").waitForExistence(timeout: 10), "Host Settings… didn't open the host's Accounts")
        XCTAssertEqual(element("settings-host-picker").value as? String, "This Mac")
    }

    /// Clicks near the row's trailing edge: a menu row answers everywhere, not only on its words.
    private func chooseFromHostMenu(_ item: String) {
        element("host-button").click()
        XCTAssertTrue(element(item).waitForExistence(timeout: 5), "no \(item) in the host's menu")
        element(item).coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).click()
    }
}
