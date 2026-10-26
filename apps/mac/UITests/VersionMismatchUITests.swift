import PercolatorProtocol
import XCTest

final class VersionMismatchUITests: PercolatorUITestCase {
    /// A daemon one protocol ahead of the app: newer, so the app never replaces it on its own and asks.
    override func makeDaemon() throws -> TestDaemon {
        try TestDaemon(protocolVersion: ProtocolVersion.current + 1)
    }

    func testReplaceAsksFirstAndNamesBothVersions() async throws {
        launchApp()

        let banner = element("connection-banner")
        XCTAssertTrue(banner.waitForExistence(timeout: 20))
        // The message is one Text; the banner may expose it as a label or a value.
        let texts = banner.staticTexts.allElementsBoundByIndex.map { "\($0.label) \($0.value as? String ?? "")" }
        let text = texts.joined(separator: " ") + " " + banner.label
        XCTAssertTrue(text.contains("protocol \(ProtocolVersion.current + 1)"), text)
        XCTAssertTrue(text.contains("protocol \(ProtocolVersion.current)"), text)

        let replace = app.buttons["replace-daemon-button"]
        XCTAssertTrue(replace.waitForExistence(timeout: 5))
        replace.click()
        let cancel = alertButton(id: "replace-daemon-confirm-cancel", title: "Cancel")
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Nothing is running in the daemon."].exists)
        cancel.click()
        XCTAssertTrue(banner.exists)
        XCTAssertFalse(daemon.replaceRequested)

        replace.click()
        let confirm = alertButton(id: "replace-daemon-confirm-replace", title: "Replace")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.click()
        let deadline = Date().addingTimeInterval(10)
        while !daemon.replaceRequested, Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(daemon.replaceRequested, "confirming Replace did not reach the replacer")
    }

    /// A button of the confirmation alert. macOS alerts don't always carry the SwiftUI accessibility identifier on
    /// their buttons, so look it up by id and fall back to its title inside the alert (dialog or sheet).
    private func alertButton(id: String, title: String) -> XCUIElement {
        let byID = app.buttons[id]
        if byID.waitForExistence(timeout: 3) { return byID }
        let dialog = app.dialogs.firstMatch.exists ? app.dialogs.firstMatch : app.sheets.firstMatch
        return dialog.buttons[title]
    }
}
