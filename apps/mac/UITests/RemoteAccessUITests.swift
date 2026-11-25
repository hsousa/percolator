import PercolatorClient
import PercolatorProtocol
import XCTest

/// Settings > Remote and Pair a device, against the app's own daemon: remote starts off (`config.json` names no port
/// and no bind, `TestDaemon(remote: .off)`), the switch turns it on with the machine's current networks (#967: the
/// daemon picks Tailscale and every real LAN; never loopback only) on a port the daemon picks, and the sheet's invitation is redeemed by a harness `RemoteDevice`
/// through the real WebSocket + Noise path. Every change is read back from the daemon, not only from the UI.
final class RemoteAccessUITests: PercolatorUITestCase {
    nonisolated private static let deviceName = "Test iPhone"

    override func makeDaemon() throws -> TestDaemon {
        try TestDaemon(remote: .off)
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

    /// Turns remote access on in Settings and waits for the daemon to listen on the machine's network (the VM's subnet):
    /// nothing to pick, the daemon takes the current networks. Returns the networks it took.
    @discardableResult private func enableRemote() async throws -> [String] {
        let toggle = element("remote-toggle")
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertFalse(isOn("remote-toggle"), "remote starts off")
        toggle.click()
        let status = try await daemon.waitForRemoteStatus("the remote listener") { $0.enabled && !$0.listening.isEmpty }
        XCTAssertEqual(status.bind ?? [], [], "no hand-written bind")
        let networks = try XCTUnwrap(status.networks)
        XCTAssertFalse(networks.isEmpty, "took no network")
        XCTAssertFalse(networks.contains { $0.hasSuffix("/0") }, "took a catch-all: \(networks)")
        let lan = networks.filter { $0 != RemoteNetwork.tailscale }
        for listening in status.listening {
            let host = String(listening[..<(listening.lastIndex(of: ":") ?? listening.endIndex)])
                .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            XCTAssertTrue(lan.contains { RemoteNetwork.contains($0, address: host) } || networks.contains(RemoteNetwork.tailscale),
                          "listens on \(listening), outside \(networks)")
        }
        return networks
    }

    /// Picks "New devices can pair" `title` from its menu.
    private func pickNewDevicePolicy(_ title: String) {
        let picker = element("invitation-only")
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        waitForEnabled("invitation-only", true)
        picker.click()
        let item = app.menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no menu item \(title)")
        item.click()
    }

    private static let invitationOnlyTitle = "With an invitation only"
    private static let approvalTitle = "With an invitation or my approval"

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
        let networks = try await enableRemote()
        let reachable = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS 'Reachable at' OR value CONTAINS 'Reachable at'"),
            object: element("remote-status")
        )
        XCTAssertEqual(XCTWaiter().wait(for: [reachable], timeout: 10), .completed, text("remote-status"))
        let networkRow = element("remote-network-\(try XCTUnwrap(networks.first))")
        XCTAssertTrue(networkRow.waitForExistence(timeout: 10), "the taken network is a row")
        XCTAssertTrue(Self.isOn(networkRow), "the taken network is checked")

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

        // The paired device is listed in the same pane (#964), revoked from its row.
        let row = element("device-row-\(Self.deviceName)")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let paired = try await daemon.pairedDevices()
        let id = try XCTUnwrap(paired.first { $0.name == Self.deviceName }?.id)
        let revoke = app.buttons["device-revoke-\(id)"]
        XCTAssertTrue(revoke.waitForExistence(timeout: 5))
        waitForEnabled("device-revoke-\(id)", true)
        revoke.click()
        let confirm = app.buttons["device-revoke-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.click()
        XCTAssertTrue(row.waitForNonExistence(timeout: 10))
        XCTAssertTrue(element("devices-empty").waitForExistence(timeout: 10))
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
        XCTAssertTrue(projectHeader("remote").waitForExistence(timeout: 20))

        openSettings(tab: "Remote access", pane: "remote-access-pane")
        pickSettingsHost("Studio")
        XCTAssertTrue(element("settings-remote-warning").waitForExistence(timeout: 10), "no warning on a remote host")

        let before = try await remote.remoteStatus()
        XCTAssertNotEqual(before.invitationOnly, true)
        pickNewDevicePolicy(Self.invitationOnlyTitle)
        let cancel = app.buttons["remote-confirm-cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "no confirmation")
        cancel.click()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        let unchanged = try await remote.remoteStatus()
        XCTAssertNotEqual(unchanged.invitationOnly, true, "a cancelled edit must not be written")

        pickNewDevicePolicy(Self.invitationOnlyTitle)
        let confirm = app.buttons["remote-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.click()
        try await remote.waitForRemoteStatus("invitation-only on the remote host") { $0.invitationOnly == true }

        // This Mac: no warning, and the same edit applies at once.
        pickSettingsHost("This Mac")
        XCTAssertTrue(element("settings-remote-warning").waitForNonExistence(timeout: 10))
        pickNewDevicePolicy(Self.invitationOnlyTitle)
        try await daemon.waitForRemoteStatus("invitation-only on This Mac") { $0.invitationOnly == true }
        XCTAssertFalse(app.buttons["remote-confirm"].exists)
    }

    func testInvitationOnlyWritesThroughAndPairNeedsRemoteOn() async throws {
        openRemoteAccess()
        // Remote is off: nothing to pair with, and the hint says why.
        XCTAssertTrue(element("pair-device").waitForExistence(timeout: 10))
        waitForEnabled("pair-device", false)
        XCTAssertTrue(text("pair-hint").contains("Turn on remote access"), text("pair-hint"))

        // Off: no Network section.
        XCTAssertFalse(element("remote-port").exists, "Network shows only while on")

        let before = try await daemon.remoteStatus()
        XCTAssertNotEqual(before.invitationOnly, true)
        pickNewDevicePolicy(Self.invitationOnlyTitle)
        try await daemon.waitForRemoteStatus("invitation-only on") { $0.invitationOnly == true }
        pickNewDevicePolicy(Self.approvalTitle)
        try await daemon.waitForRemoteStatus("invitation-only off") { $0.invitationOnly != true }

        try await enableRemote()
        waitForEnabled("pair-device", true, timeout: 20)
        XCTAssertFalse(text("pair-hint").contains("Turn on remote access"), text("pair-hint"))
        element("remote-toggle").click()
        try await daemon.waitForRemoteStatus("remote off again") { !$0.enabled }
        waitForEnabled("pair-device", false)
    }
}
