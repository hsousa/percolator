import PercolatorClient
import PercolatorProtocol
import XCTest

/// Settings > Remote access and Pair a device, against the app's own daemon: remote starts off (`config.json`
/// names a free loopback port and nothing else, `TestDaemon(remoteOffPort:)`), the toggle turns it on for This Mac only
/// (the daemon binds `127.0.0.1` at that port), and the sheet's invitation is redeemed by a harness `RemoteDevice`
/// through the real WebSocket + Noise path. Every change is read back from the daemon, not only from the UI.
final class RemoteAccessUITests: PercolatorUITestCase {
    nonisolated private static let deviceName = "Test iPhone"

    override func makeDaemon() throws -> TestDaemon {
        try TestDaemon(remoteOffPort: TestDaemon.freeLoopbackPort())
    }

    override func setUp() async throws {
        try await super.setUp()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
    }

    // MARK: Helpers

    private func openRemoteAccess() {
        launchApp()
        XCTAssertTrue(element("project-header-demo").waitForExistence(timeout: 20))
        openSettings(tab: "Remote access", pane: "remote-access-pane")
    }

    /// A toggle's state ("1" on, "0" off).
    private func isOn(_ identifier: String) -> Bool {
        let value = element(identifier).value
        return (value as? String) == "1" || (value as? Bool) == true || (value as? Int) == 1
    }

    private func waitForEnabled(_ identifier: String, _ enabled: Bool, timeout: TimeInterval = 10) {
        let predicate = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "isEnabled == %@", NSNumber(value: enabled)), object: element(identifier)
        )
        XCTAssertEqual(XCTWaiter().wait(for: [predicate], timeout: timeout), .completed, "\(identifier) isEnabled != \(enabled)")
    }

    /// The link a selectable text shows: a static text carries its string as the value, the label may be empty.
    private static func linkText(_ item: XCUIElement) -> String {
        if let value = item.value as? String, !value.isEmpty { return value }
        return item.label
    }

    /// An element's label and value together.
    private func text(_ identifier: String) -> String {
        let item = element(identifier)
        return "\(item.label) \(item.value as? String ?? "")"
    }

    /// Turns remote access on in Settings (This Mac only) and waits for the daemon to listen on its loopback port.
    private func enableRemote() async throws {
        let toggle = element("remote-toggle")
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertFalse(isOn("remote-toggle"), "remote starts off")
        toggle.click()
        let status = try await daemon.waitForRemoteStatus("the remote listener") { $0.enabled && !$0.listening.isEmpty }
        XCTAssertEqual(status.bind, ["127.0.0.1"])
    }

    /// Opens the Pair a device sheet and returns the link it shows, once the QR code is up.
    private func openPairSheet() -> String {
        waitForEnabled("pair-device", true, timeout: 20)
        app.buttons["pair-device"].click()
        XCTAssertTrue(element("pair-qr").waitForExistence(timeout: 20), "no QR code")
        let link = element("pair-link")
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        let shown = Self.linkText(link)
        XCTAssertTrue(shown.hasPrefix("percolator-dev://pair"), "link is \(shown)")
        return shown
    }

    // MARK: Tests

    func testEnablePairFromTheSheetAndRevoke() async throws {
        openRemoteAccess()
        try await enableRemote()
        let listening = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS 'Listening' OR value CONTAINS 'Listening'"),
            object: element("remote-status")
        )
        XCTAssertEqual(XCTWaiter().wait(for: [listening], timeout: 10), .completed, text("remote-status"))

        let shown = openPairSheet()
        XCTAssertTrue(element("pair-countdown").exists)
        XCTAssertTrue(element("pair-tries").exists)
        let status = try await daemon.waitForRemoteStatus("the open invitation") { $0.invitation != nil }
        XCTAssertEqual(status.invitation?.link, shown, "the sheet shows the daemon's invitation")

        let device = daemon.redeemInvitation(try PairingLink.parse(shown), deviceName: Self.deviceName)
        defer { device.cancel() }
        let link = try await device.link()
        defer { Task { await link.close() } }

        XCTAssertTrue(element("pair-result").waitForExistence(timeout: 20), "no confirmation in the sheet")
        XCTAssertTrue(text("pair-result").contains(Self.deviceName), text("pair-result"))
        XCTAssertTrue(app.buttons["pair-done"].waitForExistence(timeout: 5))
        app.buttons["pair-done"].click()
        XCTAssertTrue(element("pair-qr").waitForNonExistence(timeout: 10))

        // The paired device is listed on its own pane.
        element("settings-pane-devices").click()
        XCTAssertTrue(element("devices-pane").waitForExistence(timeout: 10))
        let row = element("device-row-\(Self.deviceName)")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        let revoke = app.buttons["device-revoke"]
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: revoke)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 5), .completed)
        revoke.click()
        let confirm = app.buttons["device-revoke-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.click()
        XCTAssertTrue(row.waitForNonExistence(timeout: 10))
        let devices = try await daemon.pairedDevices()
        XCTAssertTrue(devices.isEmpty)
    }

    func testNewCodeReplacesAndCancelCancels() async throws {
        openRemoteAccess()
        try await enableRemote()

        let first = openPairSheet()
        let old = try PairingLink.parse(first)
        app.buttons["pair-new"].click()
        let replaced = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label != %@", first), object: element("pair-link")
        )
        XCTAssertEqual(XCTWaiter().wait(for: [replaced], timeout: 20), .completed, "New code showed the same link")
        let second = Self.linkText(element("pair-link"))
        XCTAssertTrue(second.hasPrefix("percolator-dev://pair"))

        // The replaced code no longer pairs anyone.
        let stale = daemon.redeemInvitation(old, deviceName: "Stale phone")
        defer { stale.cancel() }
        do {
            _ = try await stale.link()
            XCTFail("a replaced invitation paired a device")
        } catch let error as RemoteInvitationError {
            XCTAssertNotEqual(error, .expired)
        }
        let none = try await daemon.pairedDevices()
        XCTAssertTrue(none.isEmpty)

        // Cancel closes the sheet and cancels the open invitation on the daemon.
        let open = try await daemon.remoteStatus().invitation
        XCTAssertNotNil(open)
        app.buttons["pair-cancel"].click()
        XCTAssertTrue(element("pair-qr").waitForNonExistence(timeout: 10))
        try await daemon.waitForRemoteStatus("no open invitation") { $0.invitation == nil }
        let late = daemon.redeemInvitation(try PairingLink.parse(second), deviceName: "Late phone")
        defer { late.cancel() }
        do {
            _ = try await late.link()
            XCTFail("a cancelled invitation paired a device")
        } catch is RemoteInvitationError {
            // Expected: the host no longer knows it.
        }
        let devices = try await daemon.pairedDevices()
        XCTAssertTrue(devices.isEmpty)
    }

    /// A remote host's Remote access warns, and the edits that can cut this connection off ask first (Cancel changes
    /// nothing, confirming writes to that host's daemon); This Mac's own stay unwarned and unconfirmed.
    func testRemoteHostShowsWarningAndConfirmsLockoutEdits() async throws {
        let remote = try await startRemoteDaemon()
        _ = try await remote.seed(projectName: "remote", sessions: ["remote-main"])
        launchApp()
        XCTAssertTrue(element("project-header-demo").waitForExistence(timeout: 20))
        try await addAndPairRemote(remote, name: "Studio")
        XCTAssertTrue(homeHeader("remote").waitForExistence(timeout: 20))

        openSettings(tab: "Remote access", pane: "remote-access-pane")
        pickSettingsHost("Studio")
        XCTAssertTrue(element("settings-remote-warning").waitForExistence(timeout: 10), "no warning on a remote host")

        let before = try await remote.remoteStatus()
        XCTAssertNotEqual(before.invitationOnly, true)
        let toggle = element("invitation-only")
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        waitForEnabled("invitation-only", true)
        toggle.click()
        let cancel = app.buttons["remote-confirm-cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "no confirmation")
        cancel.click()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        let unchanged = try await remote.remoteStatus()
        XCTAssertNotEqual(unchanged.invitationOnly, true, "a cancelled edit must not be written")

        toggle.click()
        let confirm = app.buttons["remote-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.click()
        try await remote.waitForRemoteStatus("invitation-only on the remote host") { $0.invitationOnly == true }

        // This Mac: no warning, and the same edit applies at once.
        pickSettingsHost("This Mac")
        XCTAssertTrue(element("settings-remote-warning").waitForNonExistence(timeout: 10))
        element("invitation-only").click()
        try await daemon.waitForRemoteStatus("invitation-only on This Mac") { $0.invitationOnly == true }
        XCTAssertFalse(app.buttons["remote-confirm"].exists)
    }

    func testInvitationOnlyWritesThroughAndPairNeedsRemoteOn() async throws {
        openRemoteAccess()
        // Remote is off: nothing to pair with, and the hint says why.
        XCTAssertTrue(element("pair-device").waitForExistence(timeout: 10))
        waitForEnabled("pair-device", false)
        XCTAssertTrue(text("pair-hint").contains("Turn on remote access"), text("pair-hint"))

        let before = try await daemon.remoteStatus()
        XCTAssertNotEqual(before.invitationOnly, true)
        element("invitation-only").click()
        try await daemon.waitForRemoteStatus("invitation-only on") { $0.invitationOnly == true }
        XCTAssertTrue(isOn("invitation-only"))
        element("invitation-only").click()
        try await daemon.waitForRemoteStatus("invitation-only off") { $0.invitationOnly != true }

        try await enableRemote()
        waitForEnabled("pair-device", true, timeout: 20)
        XCTAssertFalse(text("pair-hint").contains("Turn on remote access"), text("pair-hint"))
        element("remote-toggle").click()
        try await daemon.waitForRemoteStatus("remote off again") { !$0.enabled }
        waitForEnabled("pair-device", false)
    }
}
