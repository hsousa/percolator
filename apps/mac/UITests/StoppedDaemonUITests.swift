import XCTest

/// After the menu bar's Quit Daemon (a `daemon.shutdown` here) the window stays usable and offers Start Daemon, which
/// brings the connection back.
final class StoppedDaemonUITests: PercolatorUITestCase {
    func testAQuitDaemonOffersStartDaemonAndComesBack() async throws {
        _ = try await daemon.seed()
        launchApp()
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))

        try await daemon.requestShutdown(restart: false)
        XCTAssertTrue(element("connection-banner").waitForExistence(timeout: 20), "no banner after a requested quit")
        let start = app.buttons["start-daemon-button"]
        XCTAssertTrue(start.waitForExistence(timeout: 10), "the banner doesn't offer Start Daemon")
        XCTAssertTrue(daemon.waitUntilExited(), "a requested quit ends the daemon")

        // Under -SkipDaemonRegistration there is no launcher: Start Daemon only reconnects, so the harness runs the
        // daemon again first. A stopped store doesn't reconnect by itself: the button is still offered.
        try await daemon.start()
        XCTAssertTrue(start.exists, "the stopped app reconnected without Start Daemon")
        start.click()
        waitUntilGone("connection-banner", timeout: 30)
        XCTAssertFalse(start.exists, "the app didn't reconnect after Start Daemon")
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 10))
    }
}
