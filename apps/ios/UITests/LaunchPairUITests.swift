import XCTest

/// The harness end to end (#431): the app launches, pairs with a Mac-side fixture daemon from its invitation, and the
/// list shows that host's sessions. Until the sessions list (#434) the host row's count is what shows them.
final class LaunchPairUITests: PercolatorIOSUITestCase {
    func testUnpairedLaunchOffersPairing() throws {
        let app = launchApp(pairedWith: nil)
        XCTAssertTrue(app.descendants(matching: .any)["sessions.empty"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["sessions.pair"].exists)
    }

    func testPairsFromTheFixtureAndListsItsSessions() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main", "feature"]))
        XCTAssertEqual(fixture.sessions.map(\.name), ["demo", "feature"])
        let app = launchApp(pairedWith: fixture)
        let host = app.descendants(matching: .any)["sessions.host"]
        XCTAssertTrue(host.waitForExistence(timeout: 20))
        let connected = NSPredicate(format: "label CONTAINS %@", "Connected · 2 sessions")
        let wait = XCTNSPredicateExpectation(predicate: connected, object: host)
        await fulfillment(of: [wait], timeout: 30)
        XCTAssertFalse(app.descendants(matching: .any)["sessions.empty"].exists)
    }
}
