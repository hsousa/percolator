import Darwin
import PercolatorProtocol
import XCTest

final class RestoreUITests: PercolatorUITestCase {
    override var restoresWindows: Bool { true }

    /// Starts from no saved window state (the last run's would restore, or raise the "reopen windows?" alert).
    override func setUp() async throws {
        try await super.setUp()
        let saved = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Saved Application State/com.butitworks.percolator.debug.savedState")
        try? FileManager.default.removeItem(at: saved)
    }

    /// Quits with Cmd-Q rather than `terminate()`: a window's `@SceneStorage` is written when the app quits normally,
    /// so a force-killed app restores nothing from it (see the force-kill tests below). The app registers
    /// `NSQuitAlwaysKeepsWindows` itself, so these cover the macOS default ("Close windows when quitting an app" on).
    private func quitGracefully() {
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 20))
    }

    func testRelaunchRestoresTheSelectedSessionAndItsTabs() async throws {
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
        waitForWindowTitle("feature", timeout: 20)
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10), "open tabs come back from the daemon's layout")
        XCTAssertTrue(element("tab-diff").isSelected, "tab selection comes back from the window's state")
    }

    /// SIGKILL: no quit, so `@SceneStorage` is never flushed; the window restores from `<home>/windows.json`.
    private func forceKill() throws {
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
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? "<missing file>"
        XCTFail("windows.json never mentioned \(needles); it holds: \(text)")
    }

    func testRelaunchAfterAForceKillRestoresTheSelectedSessionAndItsTabs() async throws {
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
        waitForWindowTitle("feature", timeout: 20)
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))
        XCTAssertTrue(element("tab-diff").isSelected, "tab selection comes back from the app's copy")
    }

    func testRelaunchAfterAForceKillForgetsAClosedWindow() async throws {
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

    /// Waits until a project's `sessions.json` mentions `needle`. The daemon writes session changes (a layout among
    /// them) behind, up to 2 s later (`StateStore.defaultSaveDelay`, #646), and a SIGKILL flushes nothing: a daemon
    /// killed sooner comes back without the change.
    private func waitForSavedSessions(containing needle: String) async throws {
        let projects = daemon.home.appending(path: "projects")
        _ = try await daemon.poll("sessions.json mentioning \(needle)", timeout: .seconds(10)) {
            let directories = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
            let saved = directories.contains { directory in
                (try? String(contentsOf: directory.appending(path: "sessions.json"), encoding: .utf8))?.contains(needle) ?? false
            }
            return saved ? true : nil
        }
    }

    func testRelaunchAfterTheDaemonWasKilledBringsEverythingBack() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRoot(timeout: 20)
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))
        try await waitForSavedSessions(containing: "\"diff\"")

        quitGracefully()
        daemon.kill()
        try await daemon.start()
        launchApp()

        XCTAssertTrue(projectHeader().waitForExistence(timeout: 30))
        waitForRootTitle(timeout: 20)
        XCTAssertTrue(element("tab-diff").waitForExistence(timeout: 10))
        let (client, welcome) = try await daemon.connect()
        defer { Task { await client.close() } }
        XCTAssertEqual(welcome.snapshot.sessions.first?.id, seed.sessions[0].id)
    }
}
