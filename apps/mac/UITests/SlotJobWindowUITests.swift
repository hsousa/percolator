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

    /// A queue row opens the job's details in a popover (#746) that follows its output live; when the job ends its row
    /// lingers with the exit under the still-open popover, and Open in Window pins it in a window.
    func testAQueueRowOpensAPopoverThatFollowsTheJobAndOutlivesItsExit() async throws {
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

        let popover = element("slot-job-popover")
        XCTAssertTrue(popover.waitForExistence(timeout: 15), "clicking the queue row opened no job popover")
        // Selectable text: the title is the element's value.
        waitFor(element("slot-job-title"), label: "build")
        waitFor(element("slot-job-status"), label: "Running")
        XCTAssertTrue(outputLine("Compiling Feature.swift").waitForExistence(timeout: 10), "the snapshot's output isn't shown")
        XCTAssertTrue(element("slot-job-show-session").exists, "a session's job has no Show Session")

        // Live: a new line arrives as a delta.
        try timeline.append(lines: ["Linking Feature"])
        XCTAssertTrue(outputLine("Linking Feature").waitForExistence(timeout: 10), "a new output line didn't arrive")

        // The exit, then the job leaves the queue: the popover freezes on the final state and stays open, its row lingers
        // with the result.
        try timeline.append(lines: ["error: build failed"])
        try timeline.finish(exit: 65)
        job.process.terminate()
        let exit = element("slot-job-exit")
        XCTAssertTrue(exit.waitForExistence(timeout: 15), "no exit footer after the exit event")
        waitFor(exit, label: "Failed · exit 65")
        _ = try await daemon.poll("the job to leave the queue", timeout: .seconds(15)) { job.process.isRunning ? nil : true }
        let row = element("slots-row-\(job.id)")
        waitFor(row, label: "failed with exit 65")
        XCTAssertTrue(popover.exists, "the popover closed when its job finished")

        // Open in Window: the job's own window.
        element("slot-job-open-window").click()
        // The popover's content carries the same id as the window's: a window is there once a second copy shows, or one
        // shows with the popover gone (it closes as the window takes focus).
        let details = app.descendants(matching: .any).matching(identifier: "slot-job-window")
        let opened = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            details.count >= 2 || (!popover.exists && details.count >= 1)
        }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [opened], timeout: 15), .completed, "Open in Window opened no job window")
        waitFor(element("slot-job-exit"), label: "Failed · exit 65")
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
