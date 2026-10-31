import Darwin
import XCTest

final class CollapseGroupsUITests: PercolatorUITestCase {
    override var restoresWindows: Bool { true }

    /// Starts from no saved window state (the last run's would restore, or raise the "reopen windows?" alert).
    override func setUp() async throws {
        try await super.setUp()
        let saved = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Saved Application State/com.butitworks.percolator.debug.savedState")
        try? FileManager.default.removeItem(at: saved)
    }

    /// work/{zeta, alpha} and play/mid, each with its home (the project header) and one worktree session (distinct
    /// names), grouped by folder.
    private func seedAndGroup() async throws {
        _ = try await daemon.seed(projectName: "zeta", parent: "work", sessions: ["home", "zs"])
        _ = try await daemon.seed(projectName: "alpha", parent: "work", sessions: ["home", "as"])
        _ = try await daemon.seed(projectName: "mid", parent: "play", sessions: ["home", "ms"])
        launchApp()
        let toggle = element("group-by-folder")
        XCTAssertTrue(toggle.waitForExistence(timeout: 20), "group-by-folder not exposed")
        toggle.click()
        XCTAssertTrue(workHeader().waitForExistence(timeout: 10))
    }

    /// The group header of the `work` folder (its identifier carries the daemon's full path).
    private func workHeader() -> XCUIElement {
        let predicate = NSPredicate(format: "identifier BEGINSWITH 'group-header-' AND identifier ENDSWITH '/work'")
        return app.descendants(matching: .any).matching(predicate).firstMatch
    }

    private func waitForGone(_ identifier: String, timeout: TimeInterval = 10) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !self.element(identifier).exists }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: timeout), .completed, "\(identifier) is still shown")
    }

    private func expectCollapsed(_ collapsed: Bool, file: StaticString = #filePath, line: UInt = #line) {
        let ids = ["project-header-zeta", "project-header-alpha", "session-row-zs", "session-row-as"]
        if collapsed {
            for id in ids { waitForGone(id) }
            XCTAssertEqual(workHeader().value as? String, "collapsed", file: file, line: line)
        } else {
            for id in ids { XCTAssertTrue(element(id).waitForExistence(timeout: 10), "\(id) not shown", file: file, line: line) }
            XCTAssertEqual(workHeader().value as? String, "expanded", file: file, line: line)
        }
        // The other group is never affected.
        XCTAssertTrue(element("project-header-mid").exists, file: file, line: line)
        XCTAssertTrue(element("session-row-ms").exists, file: file, line: line)
    }

    private func waitForWindowCopy(containing needles: [String]) async throws {
        let file = daemon.home.appending(path: "windows.json")
        for _ in 0..<100 {
            if let text = try? String(contentsOf: file, encoding: .utf8), needles.allSatisfy(text.contains) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? "<missing file>"
        XCTFail("windows.json never mentioned \(needles); it holds: \(text)")
    }

    private func quitGracefully() {
        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 20))
    }

    func testCollapsingAGroupHidesItsProjectsAndSurvivesARelaunch() async throws {
        try await seedAndGroup()
        expectCollapsed(false)

        workHeader().click()
        expectCollapsed(true)

        // Expands again, then collapses for the relaunch.
        workHeader().click()
        expectCollapsed(false)
        workHeader().click()
        expectCollapsed(true)

        quitGracefully()
        launchApp()
        XCTAssertTrue(workHeader().waitForExistence(timeout: 20))
        expectCollapsed(true)
    }

    func testCollapsedGroupsComeBackAfterAForceKill() async throws {
        try await seedAndGroup()
        workHeader().click()
        expectCollapsed(true)
        try await waitForWindowCopy(containing: ["collapsedGroups", "/work"])

        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.butitworks.percolator.debug")
        let pid = try XCTUnwrap(running.first?.processIdentifier)
        XCTAssertEqual(kill(pid, SIGKILL), 0)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 20))
        launchApp()
        XCTAssertTrue(workHeader().waitForExistence(timeout: 20))
        expectCollapsed(true)
    }

    func testARestoredSelectionInACollapsedGroupExpandsIt() async throws {
        try await seedAndGroup()
        element("session-row-zs").click()
        waitForWindowTitle("zs", timeout: 10)
        workHeader().click()
        expectCollapsed(true)

        quitGracefully()
        launchApp()
        XCTAssertTrue(workHeader().waitForExistence(timeout: 20))
        // The selected session is back, so its group is open rather than hiding it.
        waitForWindowTitle("zs", timeout: 20)
        expectCollapsed(false)
    }
}
