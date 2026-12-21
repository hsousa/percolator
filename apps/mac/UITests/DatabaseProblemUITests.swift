import XCTest

/// A host whose database can't be opened (#1515): the sidebar says so instead of "No Projects".
final class DatabaseProblemUITests: PercolatorUITestCase {
    override func makeDaemon() throws -> TestDaemon {
        let daemon = try TestDaemon()
        // A folder where the file goes: SQLite can't open it.
        try FileManager.default.createDirectory(at: daemon.home.appending(path: "daemon.sqlite"), withIntermediateDirectories: true)
        return daemon
    }

    func testTheSidebarSaysTheProjectsCouldNotLoad() {
        launchApp()
        XCTAssertTrue(app.staticTexts["Couldn't Load Projects"].firstMatch.waitForExistence(timeout: 20), "no database problem in the sidebar")
        XCTAssertFalse(app.staticTexts["No Projects"].exists)
    }
}
