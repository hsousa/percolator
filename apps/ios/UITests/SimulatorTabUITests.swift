import XCTest

/// The simulator tab on iOS (#294) against a fixture daemon running the fake simulator (`FixtureSimulator`): New Tab ▸
/// opens one with no device, its picker chooses the booted iPhone, the shared surface shows it with its controls in the nav
/// bar beside the title menu (#1264; a phone's pane: device chip + Screenshot, ⋯ = Home, Rotate, Controls…, Lock, zoom;
/// all 44 pt, no in-pane bars, no frame toggle), and a screenshot shows the toast with Save… and nothing to reveal (iOS keeps no file of ours). The fake worker streams no frames, so touch over a remote lane is covered by `TouchGestureTrackerTests` and
/// a manual check.
final class SimulatorTabUITests: PercolatorCompanionUITestCase {
    /// The fake simulator's booted "iPhone 17 Pro" (`FixtureSimulator.booted`).
    private static let booted = "6F1D2B3A-0000-4000-8000-0000000000B1"

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    func testASimulatorTabPicksADeviceShowsItAndTakesAScreenshot() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"]))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10))

        // New Tab ▸ Simulator: a tab with no device yet.
        openTabsMenu(app)
        openNewTab(app, "Simulator")
        XCTAssertTrue(element(app, "simulator-surface").waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(element(app, "workspace.placeholder").exists, "a simulator tab is no placeholder on iOS")

        // The picker lists the fake devices; the booted iPhone is picked.
        let deviceButton = element(app, "simulator-device-button")
        XCTAssertTrue(deviceButton.waitForExistence(timeout: 10))
        deviceButton.tap()
        XCTAssertTrue(element(app, "simulator-picker-device-6F1D2B3A-0000-4000-8000-0000000000B2").waitForExistence(timeout: 10),
                      "the shut-down iPad is listed too")
        element(app, "simulator-picker-device-\(Self.booted)").tap()

        // The fake worker has no framebuffer (no picture, so no frame size either).
        XCTAssertTrue(element(app, "simulator-no-picture").waitForExistence(timeout: 20), app.debugDescription)
        let named = NSPredicate(format: "label CONTAINS %@", "iPhone 17 Pro")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: named, evaluatedWith: deviceButton)], timeout: 10), .completed,
                       deviceButton.label)
        // Its controls sit in the nav bar with the title menu, one size; the pane draws no bars of its own.
        let bar = app.navigationBars.firstMatch
        XCTAssertTrue(bar.descendants(matching: .any)["workspace.tabs"].firstMatch.exists, "the title menu keeps its room")
        for id in ["simulator-device-button", "simulator-screenshot", "simulator-controls"] {
            let control = bar.descendants(matching: .any)[id].firstMatch
            XCTAssertTrue(control.exists, "\(id) in the nav bar")
            XCTAssertEqual(control.frame.height, 44, accuracy: 0.5, id)
        }
        XCTAssertFalse(element(app, "simulator-bottom-bar").exists)
        for id in ["simulator-home", "simulator-rotate", "simulator-lock"] {
            XCTAssertFalse(element(app, id).exists, "\(id) is under ⋯ on a phone")
        }

        // ⋯: Home, Rotate, Lock and zoom are there; Controls… opens the panel below the bar, without the frame toggle (frameless).
        element(app, "simulator-controls").tap()
        XCTAssertTrue(app.buttons["Lock"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Home"].exists)
        XCTAssertTrue(app.buttons["Rotate"].exists)
        XCTAssertTrue(app.buttons["Zoom to Fit"].exists)
        app.buttons["Controls…"].tap()
        let popover = element(app, "simulator-controls-popover")
        XCTAssertTrue(popover.waitForExistence(timeout: 5), app.debugDescription)
        // #1254: never squeezed into the strip above the bar (a bar item's popover grows out of its glass, over the bar).
        XCTAssertGreaterThanOrEqual(popover.frame.minY, bar.frame.minY, "not above the bar (#1254)")
        XCTAssertGreaterThanOrEqual(popover.frame.height, 400, "its full height (#1254)")
        XCTAssertFalse(element(app, "simulator-frame-toggle").exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
        XCTAssertTrue(popover.waitForNonExistence(timeout: 5))

        // A screenshot: the toast (copied), Save… offered, nothing to reveal.
        element(app, "simulator-screenshot").tap()
        XCTAssertTrue(element(app, "simulator-toast").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element(app, "simulator-toast-save").exists)
        XCTAssertFalse(element(app, "simulator-toast-reveal").exists)
        element(app, "simulator-toast-close").tap()
        XCTAssertTrue(element(app, "simulator-toast").waitForNonExistence(timeout: 5))
    }

    /// #1284: in a split's right half the simulator's controls trail in it (they sat right after its title: the half was
    /// sized by the principal item's ideal width), ending with ◫ at the pane's edge. Before the split, the one pane's
    /// controls and ◫ leave room for the title menu (a phone drops it when the trailing items are too wide).
    func testASplitsSimulatorControlsTrailInTheirHalf() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"]))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10))
        openTabsMenu(app)
        openNewTab(app, "Simulator")
        XCTAssertTrue(element(app, "simulator-surface").waitForExistence(timeout: 15), app.debugDescription)

        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let toggle = element(app, "workspace.split.toggle")
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element(app, "workspace.tabs").exists, "◫ pushed out the title menu: \(app.debugDescription)")
        toggle.tap()
        let right = element(app, "workspace.split.right")
        XCTAssertTrue(right.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(right.descendants(matching: .any)["simulator-surface"].waitForExistence(timeout: 10), app.debugDescription)

        let chip = element(app, "simulator-device-button")
        XCTAssertTrue(chip.waitForExistence(timeout: 10), app.debugDescription)
        let title = element(app, "workspace.tabs.right")
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "◫ in the right half: \(app.debugDescription)")
        XCTAssertGreaterThan(chip.frame.minX, title.frame.maxX, "controls over the title: \(title.frame) \(chip.frame)")
        XCTAssertGreaterThan(toggle.frame.minX, chip.frame.maxX, "◫ ends the half: \(chip.frame) \(toggle.frame)")
        XCTAssertLessThan(right.frame.maxX - toggle.frame.maxX, 40, "◫ at the pane's edge: \(right.frame) \(toggle.frame)")
    }

    /// Full Screen (#1266) from the title menu: the device alone on black, no nav bar; the controls pill (Home, Rotate,
    /// Screenshot, ⋯, Exit) with the one-time hint; Exit leaves it with the same device shown in the pane. Entered again:
    /// no hint, the controls go after about 4 s.
    func testFullScreenEntersFromTheTitleMenuAndExitsByID() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"]))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10))
        openTabsMenu(app)
        XCTAssertFalse(tabsMenuItem(app, "Full Screen").exists, "the agent's pane has no full screen")
        openNewTab(app, "Simulator")
        let deviceButton = element(app, "simulator-device-button")
        XCTAssertTrue(deviceButton.waitForExistence(timeout: 15), app.debugDescription)
        deviceButton.tap()
        element(app, "simulator-picker-device-\(Self.booted)").tap()
        XCTAssertTrue(element(app, "simulator-no-picture").waitForExistence(timeout: 20), app.debugDescription)

        openTabsMenu(app)
        tabsMenuItem(app, "Full Screen").tap()
        let cover = element(app, "workspace.fullScreen")
        XCTAssertTrue(cover.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(cover.descendants(matching: .any)["simulator-surface"].firstMatch.exists, "the device, in the cover")
        XCTAssertFalse(app.navigationBars.firstMatch.isHittable, "no nav bar over the device")
        XCTAssertTrue(element(app, "workspace.fullScreen.hint").exists, "the first time: the hint")
        let exit = element(app, "workspace.fullScreen.exit")
        XCTAssertTrue(exit.exists, app.debugDescription)
        exit.tap()
        XCTAssertTrue(cover.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element(app, "workspace.tabs").waitForExistence(timeout: 5))
        XCTAssertTrue(deviceButton.waitForExistence(timeout: 5))
        XCTAssertTrue(deviceButton.label.contains("iPhone 17 Pro"), "the same device: \(deviceButton.label)")
        XCTAssertTrue(element(app, "simulator-no-picture").exists, "the pane shows it again")

        // Again: no hint; the controls go after about 4 s (12 under `-UITesting`; the cover's value: the pill stays laid
        // out, invisible and untouchable, so a menu or popover from it stays up). Manual: three-finger tap and shake
        // (XCUITest makes neither), Esc and ⌘↩ (hardware keys).
        openTabsMenu(app)
        tabsMenuItem(app, "Full Screen").tap()
        XCTAssertTrue(cover.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(cover.value as? String, "controls", "entering shows the controls")
        XCTAssertTrue(exit.exists)
        XCTAssertFalse(element(app, "workspace.fullScreen.hint").exists, "the hint shows once")
        for id in ["simulator-home", "simulator-rotate", "simulator-screenshot", "simulator-controls"] {
            XCTAssertTrue(element(app, id).exists, "\(id) in the pill")
        }
        XCTAssertFalse(element(app, "simulator-device-button").exists, "no picker in full screen")
        let hidden = NSPredicate(format: "value == %@", "content")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: hidden, evaluatedWith: cover)], timeout: 30), .completed,
                       "the whole screen goes to the device")
        // A tap along the top edge brings them back (the simulator can't do three fingers or a shake). The edge takes no
        // touches itself (they still reach the device): tap the screen there.
        XCTAssertTrue(element(app, "workspace.fullScreen.edge").exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 8)).tap()
        let shown = NSPredicate(format: "value == %@", "controls")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: shown, evaluatedWith: cover)], timeout: 5), .completed,
                       "the top edge summons the controls")
    }

    /// Notes mode (#1648): its composer comes under the device and goes again, the message stays, and full screen has none.
    /// Picking a control needs a picture, which a remote lane can't show of a fake device: `SimulatorNotesTests`,
    /// `SimulatorNotesModelTests` and the Mac's `SimulatorNotesUITests`.
    func testNotesModePutsItsComposerUnderTheDeviceAndKeepsItsMessage() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"]))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(element(app, "session.detail").waitForExistence(timeout: 10))
        openTabsMenu(app)
        openNewTab(app, "Simulator")
        let deviceButton = element(app, "simulator-device-button")
        XCTAssertTrue(deviceButton.waitForExistence(timeout: 15), app.debugDescription)
        deviceButton.tap()
        let device = element(app, "simulator-picker-device-\(Self.booted)")
        XCTAssertTrue(device.waitForExistence(timeout: 10))
        device.tap()
        XCTAssertTrue(device.waitForNonExistence(timeout: 10))

        openNotes(app)
        let message = element(app, "browser-notes-message")
        XCTAssertTrue(message.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(element(app, "browser-notes-hint").exists)
        XCTAssertFalse(element(app, "browser-notes-send").isEnabled, "no notes yet")
        XCTAssertTrue(element(app, "simulator-surface").exists)
        message.tap()
        app.typeText("All of it")
        attach(app, "message")

        element(app, "browser-notes-close").tap()
        XCTAssertTrue(message.waitForNonExistence(timeout: 5))
        openNotes(app)
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertEqual(message.value as? String, "All of it", "the message stays")

        openTabsMenu(app)
        tabsMenuItem(app, "Full Screen").tap()
        XCTAssertTrue(element(app, "workspace.fullScreen").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(message.exists, "no notes in full screen")
        element(app, "workspace.fullScreen.exit").tap()
        XCTAssertTrue(message.waitForExistence(timeout: 10), "as it was: \(app.debugDescription)")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// From the bar's button when it is there, else ⋯.
    private func openNotes(_ app: XCUIApplication) {
        let button = element(app, "simulator-notes-button")
        if button.waitForExistence(timeout: 2) { return button.tap() }
        element(app, "simulator-controls").tap()
        let notes = app.buttons["Add Notes to Simulator"].firstMatch
        XCTAssertTrue(notes.waitForExistence(timeout: 5), app.debugDescription)
        notes.tap()
    }
}
