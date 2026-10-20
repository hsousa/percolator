import PercolatorClient
import PercolatorProtocol
import XCTest

/// This Mac's side of pairing: the app's own daemon has remote access on (a loopback port), a harness device
/// (`RemoteDevice`: a real `RemoteConnector` with its own identity) asks to pair, the app's prompt approves or denies
/// it, and Settings > Devices lists and revokes it. Notifications are never posted under UI tests, so the prompt is the
/// only way in; no other sheet may be up for it to show.
final class DevicesUITests: PercolatorUITestCase {
    private static let deviceName = "Test iPad"

    override func makeDaemon() throws -> TestDaemon {
        try TestDaemon(remotePort: TestDaemon.freeLoopbackPort())
    }

    override func setUp() async throws {
        try await super.setUp()
        try await daemon.waitUntilListening()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
    }

    /// Waits for the prompt, checks it shows the code the device derived, and returns the (armed) button `identifier`.
    @MainActor private func armedPromptButton(_ identifier: String, for device: RemoteDevice) async throws -> XCUIElement {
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

    @MainActor func testPairingPromptApproveAndRevoke() async throws {
        launchApp()
        XCTAssertTrue(element("project-header-demo").waitForExistence(timeout: 20))

        let device = daemon.requestPairing(deviceName: Self.deviceName)
        defer { device.cancel() }
        try await armedPromptButton("pairing-approve", for: device).click()
        let link = try await device.link()
        defer { Task { await link.close() } }
        XCTAssertTrue(element("pairing-prompt-code").waitForNonExistence(timeout: 10))

        openSettings(tab: "Devices", pane: "devices-pane")
        let listening = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS 'Listening' OR value CONTAINS 'Listening'"),
            object: element("devices-remote-status")
        )
        XCTAssertEqual(XCTWaiter().wait(for: [listening], timeout: 10), .completed)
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
        XCTAssertTrue(element("devices-empty").waitForExistence(timeout: 10))
        let devices = try await daemon.pairedDevices()
        XCTAssertTrue(devices.isEmpty)
        // Revoked: the same identity is a stranger again and has to ask to pair.
        device.connect()
        let again = try await device.waitForPairing()
        XCTAssertFalse(again.code.isEmpty)
    }

    @MainActor func testPairingPromptDeny() async throws {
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
}
