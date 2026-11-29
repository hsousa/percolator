import XCTest

/// Base for the iOS UI tests (#431): each test gets its own Mac-side daemon from the harness (stopped at teardown,
/// pass or fail) and launches the app under `-UITesting`, so the app starts unpaired in throwaway storage and pairs
/// from the fixture's invitation without UI.
@MainActor
class PercolatorCompanionUITestCase: XCTestCase {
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
            // A test may have stopped it already (a host going away): gone is fine.
            do { try await harness.stop(fixture) } catch HarnessError.refused(status: 404, _) {}
        }
        return fixture
    }

    /// The shown host's status line (the sessions list's navigation subtitle, #434) once it contains `text`.
    func hostStatus(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.navigationBars.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Launches the app paired with `fixture` (nil: unpaired).
    /// `textSize`: a content size category to launch at (`UICTContentSizeCategoryAccessibilityXL`); nil = the device's.
    /// `attachFile`: what the composer's Files attaches without the system picker.
    @discardableResult
    func launchApp(pairedWith fixture: Fixture?, textSize: String? = nil, attachFile: URL? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITesting"]
        if let textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize] }
        if let fixture { app.launchArguments += ["-PercolatorPairingLink", fixture.link] }
        if let attachFile { app.launchArguments += ["-PercolatorUITestAttachFile", attachFile.path] }
        app.launch()
        return app
    }
}
