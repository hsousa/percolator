import Darwin
import PercolatorProtocol
import XCTest

final class RestoreUITests: PercolatorUITestCase {
    // TODO(#108): both tests fail on the author's machine, whatever the app does. Since macOS 27 the window state goes
    // through the `com.apple.appkit.restoration_storage` service, and for exactly `com.butitworks.percolator.debug` it
    // comes back without the `@SceneStorage` value; the same build under any other bundle ID restores fine. Likely stuck
    // OS-side state: validate after a logout or reboot, and if they pass, close #108 as environmental.

    /// Quits with Cmd-Q rather than `terminate()`: a window's `@SceneStorage` is written when the app quits normally,
    /// so a force-killed app restores nothing from it (see the force-kill tests below). The app registers
    /// `NSQuitAlwaysKeepsWindows` itself, so these cover the macOS default ("Close windows when quitting an app" on).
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
        launchApp()
        XCTAssertTrue(element("session-row-feature").waitForExistence(timeout: 20))
        element("session-row-feature").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))
        element("tab-diff").click()

        quitGracefully()
        launchApp()

        XCTAssertTrue(element("workspace").waitForExistence(timeout: 20), "a session is selected again")
        waitForWindowTitle("feature")
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10), "open tabs come back from the daemon's layout")
        XCTAssertTrue(element("tab-diff").isSelected, "tab selection comes back from the window's state")
    }

    /// SIGKILL: no quit, so `@SceneStorage` is never flushed; the window restores from `<home>/windows.json`.
    @MainActor private func forceKill() throws {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.butitworks.percolator.debug")
        let pid = try XCTUnwrap(running.first?.processIdentifier)
        XCTAssertEqual(kill(pid, SIGKILL), 0)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 20))
    }

    /// Waits until the app's copy of the window state (`windows.json`) mentions `needles`.
    private func waitForWindowCopy(containing needles: [String]) async throws {
        let file = daemon.home.appending(path: "windows.json")
        for _ in 0..<100 {
            if let text = try? String(contentsOf: file, encoding: .utf8), needles.allSatisfy(text.contains) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("windows.json never mentioned \(needles)")
    }

    @MainActor func testRelaunchAfterAForceKillRestoresTheSelectedSessionAndItsTabs() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        let feature = seed.sessions[1].id.description
        launchApp()
        XCTAssertTrue(element("session-row-feature").waitForExistence(timeout: 20))
        element("session-row-feature").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))
        element("tab-diff").click()
        try await waitForWindowCopy(containing: [feature, "diff"])

        try forceKill()
        launchApp()

        XCTAssertTrue(element("workspace").waitForExistence(timeout: 20), "a session is selected again")
        waitForWindowTitle("feature")
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))
        XCTAssertTrue(element("tab-diff").isSelected, "tab selection comes back from the app's copy")
    }

    @MainActor func testRelaunchAfterAForceKillForgetsAClosedWindow() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        let feature = seed.sessions[1].id.description
        launchApp()
        XCTAssertTrue(element("session-row-feature").waitForExistence(timeout: 20))
        element("session-row-feature").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        try await waitForWindowCopy(containing: [feature])

        // Closing the only window (⌘W) leaves the app running with no window state worth restoring.
        app.typeKey("w", modifierFlags: .command)
        let file = daemon.home.appending(path: "windows.json")
        for _ in 0..<100 {
            if let text = try? String(contentsOf: file, encoding: .utf8), !text.contains(feature) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try forceKill()
        launchApp()

        XCTAssertTrue(element("session-row-feature").waitForExistence(timeout: 20))
        XCTAssertFalse(element("workspace").exists, "the closed window's selection is not restored")
    }

    @MainActor func testRelaunchAfterTheDaemonWasKilledBringsEverythingBack() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))

        quitGracefully()
        daemon.kill()
        try await daemon.start()
        launchApp()

        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 30))
        waitForWindowTitle("main")
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))
        let (client, welcome) = try await daemon.connect()
        defer { Task { await client.close() } }
        XCTAssertEqual(welcome.snapshot.sessions.first?.id, seed.sessions[0].id)
    }
}
