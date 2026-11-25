import PercolatorClient
import PercolatorProtocol
import XCTest

/// The Settings host picker against a second harness daemon (`remote`) added through the real pairing path.
final class SettingsHostUITests: PercolatorUITestCase {
    nonisolated private static let hostName = "Studio"
    private var remote: TestDaemon!

    override func setUp() async throws {
        try await super.setUp()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        remote = try await startRemoteDaemon()
        _ = try await remote.seed(projectName: "remote", sessions: ["remote-main"])
    }

    /// An element of the Settings window only (the main window also shows `host-state` for an offline host).
    private func inSettings(_ identifier: String) -> XCUIElement {
        app.windows["com_apple_SwiftUI_Settings_window"].descendants(matching: .any)[identifier]
    }

    private func waitForEnabled(_ element: XCUIElement, _ enabled: Bool, _ message: String) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "isEnabled == %@", NSNumber(value: enabled)), object: element
        )
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 20), .completed, message)
    }

    /// #974: Settings > Remote's Name renames the picked host; the paired client follows, and an emptied name goes back
    /// to the computer's.
    func testRenamingAHostReachesThePairedClient() async throws {
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        let computer = try XCTUnwrap(Host.current().localizedName)

        // Added by address under a typed name: emptied in Edit…, it follows the host's own.
        try await addAndPairRemote(remote, name: Self.hostName)
        openSettings(tab: "Hosts", pane: "hosts-pane")
        let row = element("hosts-row-\(Self.hostName)")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        element("hosts-edit").click()
        replace(element("hosts-edit-name"), with: "")
        element("hosts-edit-save").click()
        XCTAssertTrue(element("hosts-row-\(computer)").waitForExistence(timeout: 20), "the row didn't take the host's name")

        element("settings-pane-remote-access").click()
        pickSettingsHost(computer)
        let field = inSettings("remote-host-name")
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        replace(field, with: "Build Mac\r")
        waitForPickedHost("Build Mac", "the paired client didn't follow the rename")

        replace(field, with: "\r")
        waitForPickedHost(computer, "an emptied name didn't go back to the computer's")
    }

    private func replace(_ field: XCUIElement, with text: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeKey(.delete, modifierFlags: [])
        field.typeText(text)
    }

    private func waitForPickedHost(_ name: String, _ message: String) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", name), object: element("settings-host-picker")
        )
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 20), .completed, message)
    }

    /// The picker starts on the active window's host and switches; a host that drops while its pane shows keeps the
    /// pane, read-only (an open sheet survives a blip); a host picked while unreachable shows its state.
    func testPickerSwitchesHostAndOfflineHostShowsState() async throws {
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        try await addAndPairRemote(remote, name: Self.hostName)
        XCTAssertTrue(projectHeader("remote").waitForExistence(timeout: 20))

        // The window shows Studio, so the picker starts there.
        openSettings(tab: "Accounts", pane: "accounts-pane")
        XCTAssertEqual(element("settings-host-picker").value as? String, Self.hostName)

        pickSettingsHost("This Mac")
        XCTAssertEqual(element("settings-host-picker").value as? String, "This Mac")
        XCTAssertTrue(element("accounts-pane").waitForExistence(timeout: 10))

        pickSettingsHost(Self.hostName)
        XCTAssertEqual(element("settings-host-picker").value as? String, Self.hostName)
        let add = inSettings("add-account-button")
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        waitForEnabled(add, true, "Add Account is disabled on a connected host")

        // Studio drops while its pane shows: the pane stays, read-only.
        remote.kill()
        waitForEnabled(add, false, "a reconnecting host's pane still takes edits")
        XCTAssertTrue(inSettings("accounts-pane").exists, "a reconnecting host's pane was replaced")
        XCTAssertFalse(inSettings("host-state").exists)

        // Picked again while unreachable: the host panes show its state; the App group stays usable.
        pickSettingsHost("This Mac")
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        pickSettingsHost(Self.hostName)
        XCTAssertTrue(inSettings("host-state").waitForExistence(timeout: 20))
        XCTAssertFalse(inSettings("accounts-pane").exists)
        element("settings-pane-hosts").click()
        XCTAssertTrue(element("hosts-pane").waitForExistence(timeout: 10))
    }
}
