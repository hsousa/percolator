import PercolatorProtocol
import XCTest

final class RestoreUITests: PercolatorUITestCase {
    /// Quits with Cmd-Q rather than `terminate()`: a window's `@SceneStorage` is written when the app quits normally,
    /// so a force-killed app restores nothing. Restoring after a force kill is out of scope (tracked as a follow-up).
    @MainActor private func quitGracefully() {
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 20))
    }

    /// The detail's navigation title leads the window title (the project follows as the subtitle).
    @MainActor private func waitForWindowTitle(_ title: String) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "title BEGINSWITH %@", title), object: app.windows.firstMatch
        )
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 20), .completed)
    }

    @MainActor func testRelaunchRestoresTheSelectedSessionAndItsTabs() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp(extraArguments: ["-NSQuitAlwaysKeepsWindows", "YES"])
        XCTAssertTrue(element("session-row-feature").waitForExistence(timeout: 20))
        element("session-row-feature").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))
        element("tab-diff").click()

        quitGracefully()
        launchApp(extraArguments: ["-NSQuitAlwaysKeepsWindows", "YES"])

        XCTAssertTrue(element("workspace").waitForExistence(timeout: 20), "a session is selected again")
        waitForWindowTitle("feature")
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10), "open tabs come back from the daemon's layout")
        XCTAssertTrue(element("tab-diff").isSelected, "tab selection comes back from the window's state")
    }

    @MainActor func testRelaunchAfterTheDaemonWasKilledBringsEverythingBack() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp(extraArguments: ["-NSQuitAlwaysKeepsWindows", "YES"])
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))

        quitGracefully()
        daemon.kill()
        try await daemon.start()
        launchApp(extraArguments: ["-NSQuitAlwaysKeepsWindows", "YES"])

        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 30))
        waitForWindowTitle("main")
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))
        let (client, welcome) = try await daemon.connect()
        defer { Task { await client.close() } }
        XCTAssertEqual(welcome.snapshot.sessions.first?.id, seed.sessions[0].id)
    }
}
