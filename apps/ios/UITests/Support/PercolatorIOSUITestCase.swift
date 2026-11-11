import XCTest

/// Base for the iOS UI tests (#431): each test gets its own Mac-side daemon from the harness (stopped at teardown,
/// pass or fail) and launches the app under `-UITesting`, so the app starts unpaired in throwaway storage and pairs
/// from the fixture's invitation without UI.
@MainActor
class PercolatorIOSUITestCase: XCTestCase {
    private(set) var harness: HarnessClient!

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        harness = try HarnessClient()
    }

    /// A fresh daemon with `spec`, stopped when the test ends.
    func startFixture(_ spec: FixtureSpec = FixtureSpec()) async throws -> Fixture {
        let fixture = try await harness.start(spec)
        let harness = harness!
        addTeardownBlock {
            try await harness.stop(fixture)
        }
        return fixture
    }

    /// Launches the app paired with `fixture` (nil: unpaired).
    @discardableResult
    func launchApp(pairedWith fixture: Fixture?) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITesting"]
        if let fixture { app.launchArguments += ["-PercolatorPairingLink", fixture.link] }
        app.launch()
        return app
    }
}
