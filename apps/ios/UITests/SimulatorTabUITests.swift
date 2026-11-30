import XCTest

/// The simulator tab on iOS (#294) against a fixture daemon running the fake simulator (`FixtureSimulator`): New Tab…
/// opens one with no device, its picker chooses the booted iPhone, the shared surface shows it with the top and bottom
/// bars, and a screenshot shows the toast with Save… and nothing to reveal (iOS keeps no file of
/// ours). The fake worker streams no frames, so touch over a remote lane is covered by `TouchGestureTrackerTests` and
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

        // New Tab… > Simulator: a tab with no device yet.
        element(app, "workspace.tabs").tap()
        XCTAssertTrue(element(app, "workspace.tabs.popover").waitForExistence(timeout: 5))
        element(app, "workspace.newTab").tap()
        let kind = element(app, "workspace.newTab.kind.simulator")
        XCTAssertTrue(kind.waitForExistence(timeout: 5))
        kind.tap()
        XCTAssertTrue(element(app, "simulator-surface").waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(element(app, "workspace.placeholder").exists, "a simulator tab is no placeholder on iOS")

        // The picker lists the fake devices; the booted iPhone is picked.
        let deviceButton = element(app, "simulator-device-button")
        XCTAssertTrue(deviceButton.waitForExistence(timeout: 10))
        deviceButton.tap()
        XCTAssertTrue(element(app, "simulator-picker-device-6F1D2B3A-0000-4000-8000-0000000000B2").waitForExistence(timeout: 10),
                      "the shut-down iPad is listed too")
        element(app, "simulator-picker-device-\(Self.booted)").tap()

        // Its bars; the fake worker has no framebuffer (no picture, so no frame size either).
        XCTAssertTrue(element(app, "simulator-no-picture").waitForExistence(timeout: 20), app.debugDescription)
        let named = NSPredicate(format: "label CONTAINS %@", "iPhone 17 Pro")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: named, evaluatedWith: deviceButton)], timeout: 10), .completed,
                       deviceButton.label)
        for id in ["simulator-home", "simulator-lock", "simulator-rotate", "simulator-controls"] {
            XCTAssertTrue(element(app, id).exists, id)
        }

        // A screenshot: the toast (copied), Save… offered, nothing to reveal.
        element(app, "simulator-screenshot").tap()
        XCTAssertTrue(element(app, "simulator-toast").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element(app, "simulator-toast-save").exists)
        XCTAssertFalse(element(app, "simulator-toast-reveal").exists)
        element(app, "simulator-toast-close").tap()
        XCTAssertTrue(element(app, "simulator-toast").waitForNonExistence(timeout: 5))
    }
}
