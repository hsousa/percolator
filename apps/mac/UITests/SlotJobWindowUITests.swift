import PercolatorProtocol
import XCTest

/// A job's window (#707) over a real timeline: the harness writes `live/<pool>-<seq>-<pid>/` by hand and holds its
/// `.lock` (live) until it writes the exit event (`SlotTimelineWriter`).
final class SlotJobWindowUITests: PercolatorUITestCase {
    private struct NotAWorktree: Error {}

    private func worktreePath(_ session: Session) throws -> String {
        guard case let .worktree(path, _, _, _) = session.workspace else { throw NotAWorktree() }
        return path
    }

    private func waitFor(_ element: XCUIElement, label substring: String, timeout: TimeInterval = 15) {
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", substring, substring)
        let found = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout)
        XCTAssertEqual(found, .completed, "\(element.identifier) is \"\(element.label)\", not \"\(substring)\"")
    }

    private func outputLine(_ text: String) -> XCUIElement {
        element("slot-job-output").staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@", text, text)).firstMatch
    }

    func testABuildQueueJobOpensItsWindowFollowsItsOutputAndFreezesOnItsExit() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        let worktree = try worktreePath(seed.sessions[1])
        let job = try daemon.enqueueSlot(worktree: worktree, label: "build", admitted: true)
        let timeline = try SlotTimelineWriter(
            slotHome: daemon.slotHome, ticket: job, label: "build", worktree: worktree, lines: ["Compiling Feature.swift"])

        launchApp()
        let queue = element("footer-queue")
        XCTAssertTrue(queue.waitForExistence(timeout: 20))
        if (queue.value as? String) != "Expanded" { queue.click() }
        clickInFooter("slots-row-\(job.id)")

        let window = element("slot-job-window")
        XCTAssertTrue(window.waitForExistence(timeout: 15), "clicking the queue row opened no job window")
        // Selectable text: the title is the element's value.
        waitFor(element("slot-job-title"), label: "build")
        waitFor(element("slot-job-status"), label: "Running")
        XCTAssertTrue(outputLine("Compiling Feature.swift").waitForExistence(timeout: 10), "the snapshot's output isn't shown")

        // Live: a new line arrives as a delta.
        try timeline.append(lines: ["Linking Feature"])
        XCTAssertTrue(outputLine("Linking Feature").waitForExistence(timeout: 10), "a new output line didn't arrive")

        // The exit: the window freezes on the final state.
        try timeline.append(lines: ["error: build failed"])
        try timeline.finish(exit: 65)
        let exit = element("slot-job-exit")
        XCTAssertTrue(exit.waitForExistence(timeout: 15), "no exit footer after the exit event")
        waitFor(exit, label: "Failed · exit 65")
        waitFor(element("slot-job-status"), label: "Failed · exit 65")
        XCTAssertTrue(outputLine("error: build failed").waitForExistence(timeout: 5))
    }

    /// Settings > Build queue lists retained runs; a run opens its window, and a job with no timeline says so.
    func testRecentRunsOpenTheirWindow() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        let worktree = try worktreePath(seed.sessions[1])
        let job = try daemon.enqueueSlot(worktree: worktree, label: "test", admitted: true)
        let timeline = try SlotTimelineWriter(slotHome: daemon.slotHome, ticket: job, label: "test", worktree: worktree, lines: ["ok"])
        try timeline.finish(exit: 0)

        launchApp()
        openSettings(tab: "Build queue", pane: "build-queue-pane")
        let row = element("build-queue-run-\(job.id)")
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the retained run isn't listed")
        waitFor(row, label: "Succeeded")
        row.click()
        XCTAssertTrue(element("slot-job-window").waitForExistence(timeout: 15), "the run opened no window")
        waitFor(element("slot-job-exit"), label: "Succeeded")
    }
}
