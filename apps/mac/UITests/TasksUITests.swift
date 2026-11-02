import XCTest

final class TasksUITests: PercolatorUITestCase {
    /// Opens a seeded session and sends a first prompt, so the fake `claude` starts its tasks: the project's home, or
    /// with `worktree` a worktree session named "work" (a sidebar row of its own; the home is the project header).
    private func startTasks(worktree: Bool = false) async throws -> String {
        try installTasksFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: worktree ? ["main", "work"] : ["main"])
        launchApp()
        if worktree {
            XCTAssertTrue(element("session-row-work").waitForExistence(timeout: 20))
            element("session-row-work").click()
        } else {
            selectHomeAgent(timeout: 20)
        }
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("build it")
        element("composer-send").click()
        return seed.sessions[worktree ? 1 : 0].agents[0].id.description
    }

    func testTheChipOpensTheTabAndBothKindsDrillDown() async throws {
        _ = try await startTasks()
        let chip = element("tasks-chip")
        XCTAssertTrue(chip.waitForExistence(timeout: 20))
        XCTAssertTrue(chip.label.contains("1 running"), "the chip counts the running command, got \(chip.label)")
        chip.click()

        XCTAssertTrue(element("tasks-list").waitForExistence(timeout: 10))
        XCTAssertTrue(element("task-row-cmd1").exists)
        XCTAssertTrue(element("task-row-sub1").exists)
        XCTAssertTrue(element("task-stop-cmd1").exists, "a running command can be stopped")
        XCTAssertFalse(element("task-stop-sub1").exists, "a finished subagent can't")

        // A subagent: its type, usage and its own transcript.
        element("task-row-sub1").click()
        XCTAssertTrue(element("task-detail").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Looking at the diff now."].waitForExistence(timeout: 10))
        element("task-back").click()
        XCTAssertTrue(element("tasks-list").waitForExistence(timeout: 10))

        // A command: the tail of its output file.
        element("task-row-cmd1").click()
        XCTAssertTrue(element("task-detail").waitForExistence(timeout: 10))
        let tail = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "step two done")).firstMatch
        XCTAssertTrue(tail.waitForExistence(timeout: 10))
    }

    func testStoppingTheCommandMovesItToFinishedAndTheChipOffersTheList() async throws {
        let agent = try await startTasks()
        XCTAssertTrue(element("tasks-chip").waitForExistence(timeout: 20))
        element("tasks-chip").click()
        XCTAssertTrue(element("task-stop-cmd1").waitForExistence(timeout: 10))
        element("task-stop-cmd1").click()
        waitUntilGone("task-stop-cmd1", timeout: 20)
        // Back to the agent: nothing runs, but tasks exist.
        selectTab("tab-agent:\(agent)")
        let chip = element("tasks-chip")
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        XCTAssertTrue(chip.label.contains("View tasks"), "got \(chip.label)")
    }

    /// The row is one combined element: the capsule's label ("1 running task") joins the row's label ("work, 1 running
    /// task"; the status badges land in its value instead), so the capsule's own `session-running-tasks` id isn't exposed
    /// and the query reads the row.
    func testTheSidebarRowCountsARunningBackgroundCommand() async throws {
        _ = try await startTasks(worktree: true)
        XCTAssertTrue(element("tasks-chip").waitForExistence(timeout: 20))
        // The daemon holds the count (so a failure below is the row's, not the daemon's).
        var stored: Int?
        for _ in 0..<20 {
            stored = try await daemon.withConnection { _, welcome in welcome.snapshot.sessions.first { $0.name == "work" }?.agents[0].runningTasks }
            if stored == 1 { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertEqual(stored, 1, "the daemon counts the running command")
        let counted = NSPredicate(format: "label CONTAINS %@", "1 running task")
        let row = element("session-row-work")
        let shown = XCTNSPredicateExpectation(predicate: counted, object: row)
        XCTAssertEqual(
            XCTWaiter().wait(for: [shown], timeout: 10), .completed,
            "the row counts the running command, got label \(row.label) value \(String(describing: row.value))")

        element("tasks-chip").click()
        XCTAssertTrue(element("task-stop-cmd1").waitForExistence(timeout: 10))
        element("task-stop-cmd1").click()
        waitUntilGone("task-stop-cmd1", timeout: 20)
        let none = NSCompoundPredicate(notPredicateWithSubpredicate: NSPredicate(format: "label CONTAINS %@", "running task"))
        let gone = XCTNSPredicateExpectation(predicate: none, object: element("session-row-work"))
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed, "the capsule leaves once nothing runs")
    }

    func testOpenInTasksFromTheSubagentBlockSelectsThatTask() async throws {
        _ = try await startTasks()
        XCTAssertTrue(element("tool-line-toolu_sub").waitForExistence(timeout: 20))
        element("tool-line-toolu_sub").click()
        XCTAssertTrue(element("open-in-tasks").waitForExistence(timeout: 10))
        element("open-in-tasks").click()
        XCTAssertTrue(element("task-detail").waitForExistence(timeout: 10))
        XCTAssertTrue(element("task-back").exists)
    }

    func testTheAddMenuOpensTheTabAndItComesBackAfterARelaunch() async throws {
        try installRecordedFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let tab = "tab-tasks:\(seed.sessions[0].agents[0].id)"
        launchApp()
        selectHome(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 10))
        element("toolbar-add").click()
        XCTAssertTrue(element("add-tasks").waitForExistence(timeout: 5))
        element("add-tasks").click()
        XCTAssertTrue(element(tab).waitForExistence(timeout: 10))
        XCTAssertTrue(element("tasks-empty").waitForExistence(timeout: 10), "an agent that never ran a task shows the empty state")

        // The daemon keeps the layout: a fresh app window finds the tab again.
        app.terminate()
        launchApp()
        selectHome(timeout: 20)
        XCTAssertTrue(element(tab).waitForExistence(timeout: 10))
    }
}
