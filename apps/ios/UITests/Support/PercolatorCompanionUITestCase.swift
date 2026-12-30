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

    /// Opens the workspace's title menu (#1262). Its items carry no ids (a system menu drops them): find them by title
    /// with `tabsMenuItem`.
    func openTabsMenu(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let title = app.descendants(matching: .any)["workspace.tabs"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
        title.tap()
        XCTAssertTrue(tabsMenuItem(app, "New Tab").waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
    }

    /// An item of the open title menu by its title: a tab row (its tab's title), New Tab and its kinds, Full Screen,
    /// Swap Sides, Show Alone, Close Tab.
    func tabsMenuItem(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.collectionViews.buttons[title].firstMatch
    }

    /// With the title menu open: New Tab, the palette's Open… (#1428), then its `kind` row by title ("Terminal",
    /// "Browser", "Simulator", "Diff", "Files").
    func openNewTab(_ app: XCUIApplication, _ kind: String, file: StaticString = #filePath, line: UInt = #line) {
        tabsMenuItem(app, "New Tab").tap()
        let item = newTabRow(app, kind)
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
        // Typed, not tapped: a tap while the sheet and its keyboard still move can land outside it and dismiss it.
        app.typeText(kind + "\n")
        XCTAssertTrue(item.waitForNonExistence(timeout: 5), app.debugDescription, file: file, line: line)
    }

    /// The New Tab palette's row for `kind` (its title).
    func newTabRow(_ app: XCUIApplication, _ kind: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier ENDSWITH %@", ":kind:\(kind.lowercased())")).firstMatch
    }

    /// Launches the app paired with `fixture` (nil: unpaired).
    /// `textSize`: a content size category to launch at (`UICTContentSizeCategoryAccessibilityXL`); nil = the device's.
    /// `attachFile`: what the composer's Files attaches without the system picker.
    @discardableResult
    func launchApp(pairedWith fixture: Fixture?, textSize: String? = nil, attachFile: URL? = nil,
                   showsBrowserPage: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITesting"]
        if let textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize] }
        if let fixture { app.launchArguments += ["-PercolatorPairingLink", fixture.link] }
        if let attachFile { app.launchArguments += ["-PercolatorUITestAttachFile", attachFile.path] }
        if showsBrowserPage { app.launchArguments.append("-PercolatorUITestBrowserPage") }
        app.launch()
        return app
    }
}
