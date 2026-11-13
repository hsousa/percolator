import XCTest

/// Pairing from a scanned code (#433), against a Mac-side fixture daemon: the Debug stand-in scanner (the simulator has
/// no camera) feeds the same path as the camera, then Confirm → Pair over the real WebSocket + Noise invited handshake.
final class PairingUITests: PercolatorCompanionUITestCase {
    private func launch(scanning link: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITesting", "-PercolatorScanLink", link]
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func waitFor(_ element: XCUIElement, labelContaining text: String, timeout: TimeInterval = 30) async {
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout)
    }

    /// Opens Pair a Host and scans the stand-in's link.
    private func scan(_ app: XCUIApplication) {
        let pair = app.buttons["sessions.pair"]
        XCTAssertTrue(pair.waitForExistence(timeout: 10))
        pair.tap()
        let scan = app.buttons["pair.debug.scan"]
        XCTAssertTrue(scan.waitForExistence(timeout: 10))
        scan.tap()
    }

    func testScansConfirmsPairsAndListsTheHost() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"]))
        let app = launch(scanning: fixture.link)
        scan(app)

        XCTAssertTrue(element(app, "pair.confirm.host").waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "pair.confirm.key").exists)
        let route = element(app, "pair.confirm.route.0")
        XCTAssertTrue(route.exists)
        // The fixture listens on this Mac's loopback, which the simulator shares.
        await waitFor(route, labelContaining: "Reachable")

        let name = app.textFields["pair.confirm.name"]
        XCTAssertTrue(name.exists)
        name.tap()
        let current = (name.value as? String) ?? ""
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count) + "UI Test Phone")
        app.buttons["pair.confirm.pair"].tap()

        XCTAssertTrue(hostStatus(app, containing: "Connected").waitForExistence(timeout: 30))
        XCTAssertFalse(element(app, "pair.confirm.pair").exists, "the sheet closes once connected")
    }

    func testALinkForTheOtherBuildIsRefusedWhileScanning() async throws {
        let fixture = try await startFixture()
        let release = fixture.link.replacingOccurrences(of: "percolator-dev://", with: "percolator://")
        let app = launch(scanning: release)
        scan(app)
        let message = element(app, "pair.scan.message")
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        XCTAssertTrue(message.label.contains("This link is for Percolator,"), message.label)
        XCTAssertFalse(element(app, "pair.confirm.pair").exists)
    }

    func testAUsedInvitationFailsAndOffersScanAgain() async throws {
        let fixture = try await startFixture()
        // Another device (a first launch) spends the invitation.
        let first = launchApp(pairedWith: fixture)
        XCTAssertTrue(hostStatus(first, containing: "Connected").waitForExistence(timeout: 30))
        first.terminate()

        let app = launch(scanning: fixture.link)
        scan(app)
        let pair = app.buttons["pair.confirm.pair"]
        XCTAssertTrue(pair.waitForExistence(timeout: 10))
        pair.tap()
        let failed = element(app, "pair.failed")
        XCTAssertTrue(failed.waitForExistence(timeout: 30))
        XCTAssertTrue(failed.label.hasPrefix("Already used."), failed.label)
        app.buttons["pair.scanAgain"].tap()
        XCTAssertTrue(app.buttons["pair.debug.scan"].waitForExistence(timeout: 10))
        // Closed: no host was saved, so the shell still offers pairing.
        app.buttons["pair.close"].tap()
        XCTAssertTrue(element(app, "sessions.empty").waitForExistence(timeout: 10), "nothing was saved")
        XCTAssertFalse(app.buttons["host-button"].exists)
    }
}
