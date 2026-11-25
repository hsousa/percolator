import PercolatorClient
import PercolatorProtocol
import XCTest

/// This Mac's side of pairing: the app's own daemon has remote access on (a loopback port), a harness device
/// (`RemoteDevice`: a real `RemoteConnector` with its own identity) asks to pair, the app's prompt approves or denies
/// it, and Settings > Remote's Devices section lists and revokes it. Notifications are never posted under UI tests, so the prompt is the
/// only way in; no other sheet may be up for it to show.
final class DevicesUITests: PercolatorUITestCase {
    private static let deviceName = "Test iPad"

    override func makeDaemon() throws -> TestDaemon {
        try TestDaemon(remote: .on)
    }

    override func setUp() async throws {
        try await super.setUp()
        try await daemon.waitUntilListening()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
    }

    /// Waits for the prompt, checks it shows the code the device derived, and returns the (armed) button `identifier`.
    private func armedPromptButton(_ identifier: String, for device: RemoteDevice) async throws -> XCUIElement {
        let code = element("pairing-prompt-code")
        XCTAssertTrue(code.waitForExistence(timeout: 20), "no pairing prompt")
        let info = try await device.waitForPairing()
        XCTAssertEqual((code.value as? String) ?? code.label, info.code, "the prompt's code isn't the device's")
        let button = app.buttons[identifier]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        // The buttons arm a second after the prompt appears (a stray Return never approves).
        let armed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: button)
        XCTAssertEqual(XCTWaiter().wait(for: [armed], timeout: 10), .completed, "\(identifier) never armed")
        return button
    }

    /// "3f9a…d2e1": the daemon's host key's first two and last two bytes in hex (as the section shows it).
    private func hostKeyFingerprint() async throws -> String {
        let status = try await daemon.remoteStatus()
        let key = try XCTUnwrap(status.hostKey.flatMap { Data(base64URL: $0) }, "the daemon reports no host key")
        XCTAssertGreaterThanOrEqual(key.count, 4)
        let hex = key.map { String(format: "%02x", $0) }
        return "\(hex[0])\(hex[1])…\(hex[hex.count - 2])\(hex[hex.count - 1])"
    }

    func testPairingPromptApproveAndRevoke() async throws {
        launchApp()
        XCTAssertTrue(element("project-header-demo").waitForExistence(timeout: 20))

        let device = daemon.requestPairing(deviceName: Self.deviceName)
        defer { device.cancel() }
        try await armedPromptButton("pairing-approve", for: device).click()
        let link = try await device.link()
        defer { Task { await link.close() } }
        XCTAssertTrue(element("pairing-prompt-code").waitForNonExistence(timeout: 10))

        openSettings(tab: "Remote access", pane: "remote-access-pane")
        // The harness listens on loopback only: on, but no device could find it, so the header asks for a network
        // (#964, #967) and the Network section (checklist + port) shows.
        let unreachable = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS 'Not reachable' OR value CONTAINS 'Not reachable'"),
            object: element("remote-status")
        )
        XCTAssertEqual(XCTWaiter().wait(for: [unreachable], timeout: 10), .completed)
        XCTAssertTrue(element("remote-status-detail").exists)
        XCTAssertTrue(element("remote-port").exists)
        // The host key's fingerprint shows from the pushed status, with no pairing sheet open.
        let fingerprint = try await hostKeyFingerprint()
        let key = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", fingerprint, fingerprint),
            object: element("remote-key")
        )
        XCTAssertEqual(XCTWaiter().wait(for: [key], timeout: 10), .completed, "no fingerprint \(fingerprint) in remote-key")
        XCTAssertFalse(element("pair-qr").exists)
        // The device list is in the same pane (#964).
        let row = element("device-row-\(Self.deviceName)")
        XCTAssertTrue(row.waitForExistence(timeout: 10))

        // Live state: connected while the device's link is open, gone when it closes (no reopen of the pane).
        let paired = try await daemon.pairedDevices()
        let id = try XCTUnwrap(paired.first { $0.name == Self.deviceName }?.id)
        let connected = element("device-connected-\(id)")
        XCTAssertTrue(connected.waitForExistence(timeout: 10), "the connected device isn't marked connected")
        // Its kind, from the hello it connected with (#433).
        let kind = element("device-kind-\(id)")
        XCTAssertTrue(kind.waitForExistence(timeout: 10), "the device's kind isn't shown")
        XCTAssertTrue(kind.label.contains("iPhone or iPad") || (kind.value as? String)?.contains("iPhone or iPad") == true)
        await link.close()
        XCTAssertTrue(connected.waitForNonExistence(timeout: 10), "the device is still marked connected after closing")

        let revoke = app.buttons["device-revoke-\(id)"]
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: revoke)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 5), .completed)
        revoke.click()
        let confirm = app.buttons["device-revoke-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.click()

        XCTAssertTrue(row.waitForNonExistence(timeout: 10))
        XCTAssertTrue(element("devices-empty").waitForExistence(timeout: 10))
        let devices = try await daemon.pairedDevices()
        XCTAssertTrue(devices.isEmpty)
        // Revoked: the same identity is a stranger again and has to ask to pair.
        device.connect()
        let again = try await device.waitForPairing()
        XCTAssertFalse(again.code.isEmpty)
    }

    func testPairingPromptDeny() async throws {
        launchApp()
        XCTAssertTrue(element("project-header-demo").waitForExistence(timeout: 20))

        let device = daemon.requestPairing(deviceName: Self.deviceName)
        defer { device.cancel() }
        try await armedPromptButton("pairing-deny", for: device).click()
        do {
            _ = try await device.link()
            XCTFail("a denied device connected")
        } catch let error as RemoteTrustError {
            XCTAssertEqual(error, .pairingDenied)
        }
        XCTAssertTrue(element("pairing-prompt-code").waitForNonExistence(timeout: 10))
        let devices = try await daemon.pairedDevices()
        XCTAssertTrue(devices.isEmpty)
    }

    /// #524: someone typing presses Return as the prompt pops up: once armed, Return denies, never approves.
    func testPairingPromptReturnDenies() async throws {
        launchApp()
        XCTAssertTrue(element("project-header-demo").waitForExistence(timeout: 20))

        let device = daemon.requestPairing(deviceName: Self.deviceName)
        defer { device.cancel() }
        _ = try await armedPromptButton("pairing-deny", for: device)
        app.typeKey(.return, modifierFlags: [])
        do {
            _ = try await device.link()
            XCTFail("Return paired the device")
        } catch let error as RemoteTrustError {
            XCTAssertEqual(error, .pairingDenied)
        }
        XCTAssertTrue(element("pairing-prompt-code").waitForNonExistence(timeout: 10))
        let devices = try await daemon.pairedDevices()
        XCTAssertTrue(devices.isEmpty)
    }
}
