import XCTest

/// The harness end to end (#431): the app launches, pairs with a Mac-side fixture daemon from its invitation, and the
/// sessions list shows that host's sessions under its name and status.
final class LaunchPairUITests: PercolatorCompanionUITestCase {
    func testUnpairedLaunchOffersPairing() throws {
        let app = launchApp(pairedWith: nil)
        XCTAssertTrue(app.descendants(matching: .any)["sessions.empty"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["sessions.pair"].exists)
    }

    func testPairsFromTheFixtureAndListsItsSessions() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"]))
        XCTAssertEqual(fixture.sessions.map(\.name), ["demo", "feature"])
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(hostStatus(app, containing: "Connected · 2 sessions").waitForExistence(timeout: 30))
        XCTAssertFalse(app.descendants(matching: .any)["sessions.empty"].exists)
    }
}
