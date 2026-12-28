import PercolatorClient
import PercolatorProtocol
import XCTest

/// #1648: a note picked on a control of an app in a simulator, written and sent to the session's agent. `FakeSimulator`'s
/// iPhone shows a black screen whose app has one button, "Buy", at x 0.2...0.8, y 0.3...0.4.
final class SimulatorNotesUITests: PercolatorUITestCase {
    override func makeDaemon() throws -> TestDaemon { try TestDaemon(simulators: true) }

    func testANoteIsPickedWrittenAndSent() async throws {
        try installRecordedFakeClaude()
        try daemon.enableFakeFramebuffer(FakeSimulator.booted)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "work"])
        launchApp()
        XCTAssertTrue(element("session-row-work").waitForExistence(timeout: 20))
        element("session-row-work").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))
        addTab("simulator")
        XCTAssertTrue(element("simulator-surface").waitForExistence(timeout: 10))
        element("simulator-device-button").click()
        XCTAssertTrue(element("simulator-picker").waitForExistence(timeout: 5))
        element("simulator-picker-device-\(FakeSimulator.booted)").click()
        XCTAssertTrue(element("simulator-screenshot").waitForEnabled(timeout: 10), "the device attached")

        let button = element("simulator-notes-button")
        XCTAssertTrue(button.waitForExistence(timeout: 5), app.debugDescription)
        button.click()
        XCTAssertTrue(element("browser-notes-hint").waitForExistence(timeout: 10))
        XCTAssertTrue(element("browser-notes-message").exists)
        XCTAssertFalse(element("simulator-bottom-bar").exists, "the composer takes its place")
        let highlight = element("browser-notes-highlight")
        let buy = element("simulator-surface").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        // The device moved up for the composer: the button lies a little above the middle of the pane.
        buy.hover()
        XCTAssertTrue(highlight.waitForExistence(timeout: 20), "the control under the pointer")
        attach("picking")
        highlight.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        let field = element("browser-note-field")
        XCTAssertTrue(field.waitForExistence(timeout: 20), "the new note's editor")
        app.typeText("Make it bigger\r")
        waitUntilGone("browser-note-field")
        let chip = element("browser-note-chip-1")
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        XCTAssertTrue(chip.label.contains("Make it bigger") && chip.label.contains("Buy"), chip.label)
        XCTAssertTrue(element("browser-note-pin-1").waitForExistence(timeout: 10))
        attach("a note")

        // Closing the tab would lose the note: it asks.
        app.typeKey("w", modifierFlags: .command)
        let cancel = app.sheets.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "no question before closing")
        cancel.click()

        // The device goes off: the note can still be read and changed.
        element("simulator-device-button").click()
        XCTAssertTrue(element("simulator-picker-shutdown").waitForEnabled(timeout: 5))
        element("simulator-picker-shutdown").click()
        XCTAssertTrue(element("browser-note-pin-1").waitForNonExistence(timeout: 15), "no pin without a picture")
        chip.click()
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no editor without a picture")
        XCTAssertLessThanOrEqual(field.frame.maxY, element("browser-notes-message").frame.minY, "over the composer, not under it")
        app.typeText(", please")
        attach("off")
        app.typeText("\r")
        waitUntilGone("browser-note-field")
        XCTAssertTrue(chip.label.contains("please"), chip.label)

        element("browser-notes-send").click()
        waitUntilGone("browser-notes-message")
        XCTAssertTrue(element("simulator-surface").exists, "the device stays")
        let show = element("browser-notes-show")
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        let sent = try await daemon.poll("the tab's notes are gone", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.name == "work" }?.simulatorTabs?.first { $0.noteCount == nil }
        }
        XCTAssertNil(sent.noteCount)
        XCTAssertNil(try daemon.fakeSimulatorValue(FakeSimulator.booted, "touch"), "notes mode touched the app")
        show.click()
        XCTAssertTrue(app.scrollViews["transcript"].firstMatch.waitForExistence(timeout: 10))
        attach("sent")
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
