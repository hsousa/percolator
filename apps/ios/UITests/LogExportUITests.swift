import XCTest

/// Settings ▸ About ▸ Export Logs… (#1258): the row exists and writes a non-empty file holding this run's link entries
/// (the connect to the harness's daemon logs a Welcome). Under `-UITesting` the file's name and size show in
/// `settings.export-logs-result` instead of the share sheet (a manual check).
final class LogExportUITests: PercolatorCompanionUITestCase {
    /// Scrolls the form until `target` is hittable: down first, then back up.
    private func reveal(_ target: XCUIElement, in app: XCUIApplication) {
        var swipes = 0
        while !target.isHittable, swipes < 8 {
            app.swipeUp()
            swipes += 1
        }
        while !target.isHittable, swipes < 16 {
            app.swipeDown()
            swipes += 1
        }
    }

    func testExportLogsWritesAFileWithThisRunsEntries() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"]))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(hostStatus(app, containing: "Connected").waitForExistence(timeout: 30))
        app.buttons["shell.settings"].tap()
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 5))

        // The last section: a lazy form makes its rows only once scrolled to.
        let export = app.buttons["settings.export-logs"]
        reveal(export, in: app)
        XCTAssertTrue(export.waitForExistence(timeout: 5), app.debugDescription)
        export.tap()

        let result = app.descendants(matching: .any).matching(identifier: "settings.export-logs-result").firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 30), "no export result")
        reveal(result, in: app)
        let text = "\(result.label) \(result.value as? String ?? "")"
        XCTAssertTrue(text.contains("Percolator-Logs-"), text)
        XCTAssertTrue(text.contains(".txt"), text)
        XCTAssertFalse(text.contains(" 0 bytes"), text)
        XCTAssertFalse(text.contains(" 0 entries"), "the connect's link entries are missing: \(text)")
    }
}
