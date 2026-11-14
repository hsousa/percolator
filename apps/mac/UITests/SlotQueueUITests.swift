import PercolatorProtocol
import XCTest

/// The machine-wide build/test queue (#192) over a real queue: the harness daemon watches a throwaway `XCSLOT_HOME`
/// with pid liveness, and the test writes tickets owned by `/bin/sleep` processes (`TestDaemon.enqueueSlot`).
final class SlotQueueUITests: PercolatorUITestCase {
    private struct NotAWorktree: Error {}

    private func worktreePath(_ session: Session) throws -> String {
        guard case let .worktree(path, _, _, _) = session.workspace else { throw NotAWorktree() }
        return path
    }

    /// Clicks the footer's queue card header open (value Collapsed → Expanded).
    private func expandQueue(_ queue: XCUIElement) {
        if (queue.value as? String) != "Expanded" { queue.click() }
        let expanded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'Expanded'"), object: queue)
        XCTAssertEqual(XCTWaiter().wait(for: [expanded], timeout: 5), .completed, "the queue card didn't expand")
    }

    func testTheQueueShowsInTheSidebarAndStatusBarAndRunsNextAndCancels() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature", "other"])
        let feature = seed.sessions[1]
        let other = seed.sessions[2]
        let featurePath = try worktreePath(feature)
        // Another worktree's UI tests hold the slot; this session's build waits behind them.
        let running = try daemon.enqueueSlot(worktree: try worktreePath(other), label: "test --ui", admitted: true)
        let waiting = try daemon.enqueueSlot(worktree: featurePath, label: "build", admitted: false)

        launchApp()
        let row = element("session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        // The row combines its children: the chip's label (who it waits behind) is in the row's label.
        let queued = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'Queued · 1st'"), object: row)
        XCTAssertEqual(XCTWaiter().wait(for: [queued], timeout: 20), .completed, "row label is \"\(row.label)\"")

        row.click()
        waitForWindowTitle("feature")

        // The status bar under the session's composer says the same.
        let status = element("status-slot")
        XCTAssertTrue(status.waitForExistence(timeout: 20), "no status-slot in the status bar")
        let statusQueued = NSPredicate(format: "label CONTAINS 'Queued · 1st' OR value CONTAINS 'Queued · 1st'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: statusQueued, object: status)], timeout: 10), .completed)

        // The queue lives in the sidebar footer now: the toolbar has no button for it.
        XCTAssertFalse(element("toolbar-slots").exists, "the toolbar still has the queue button")
        let queue = element("footer-queue")
        XCTAssertTrue(queue.waitForExistence(timeout: 10))
        expandQueue(queue)
        let runningRow = element("slots-row-\(running.id)")
        let waitingRow = element("slots-row-\(waiting.id)")
        XCTAssertTrue(runningRow.waitForExistence(timeout: 5))
        XCTAssertTrue(waitingRow.exists)
        // Rows are titled by their session; the project moves to the detail, the position is gone (#596).
        XCTAssertTrue(runningRow.label.hasPrefix("other, demo · test --ui · running"), "running row label: \(runningRow.label)")
        XCTAssertTrue(waitingRow.label.hasPrefix("feature, demo · build · waiting"), "waiting row label: \(waitingRow.label)")
        let pool = element("slots-pool-xcode")
        XCTAssertTrue(pool.exists)
        XCTAssertTrue(pool.label.contains("Xcode") && pool.label.contains(" of "), "pool meter label: \(pool.label)")
        // Row actions show only on hover (hidden ones leave the accessibility tree; the row's named actions cover
        // VoiceOver). The pointer is on the card header now.
        XCTAssertFalse(element("slots-run-next-\(waiting.id)").exists, "Run Next shows without hover")
        XCTAssertFalse(element("slots-cancel-\(waiting.id)").exists, "Cancel shows without hover")
        // A hovered running job shows Cancel but no Run next.
        runningRow.hover()
        XCTAssertTrue(element("slots-cancel-\(running.id)").waitForExistence(timeout: 5), "hover didn't reveal Cancel")
        XCTAssertFalse(element("slots-run-next-\(running.id)").exists)

        // Run next: the daemon writes the pool's priority for the session's worktree.
        waitingRow.hover()
        let runNext = element("slots-run-next-\(waiting.id)")
        XCTAssertTrue(runNext.waitForExistence(timeout: 5), "hover didn't reveal Run Next")
        runNext.click()
        let worktreeName = (featurePath as NSString).lastPathComponent
        _ = try await daemon.poll("the priority file", timeout: .seconds(10)) {
            self.daemon.slotPriority().flatMap { $0.contains(worktreeName) ? $0 : nil }
        }

        // Cancelling a running job asks first; cancelling the question keeps it, confirming stops its owner, and the
        // job leaves the queue.
        runningRow.hover()
        XCTAssertTrue(element("slots-cancel-\(running.id)").waitForExistence(timeout: 5))
        element("slots-cancel-\(running.id)").click()
        XCTAssertTrue(element("slots-stop-confirm").waitForExistence(timeout: 5), "stopping a running job didn't ask first")
        element("slots-stop-cancel").click()
        waitUntilGone("slots-stop-confirm", timeout: 5)
        XCTAssertTrue(element("slots-row-\(running.id)").exists, "declining the stop removed the job")
        // A clicked action drops the hover: move off the row and back to reveal it again.
        queue.hover()
        runningRow.hover()
        XCTAssertTrue(element("slots-cancel-\(running.id)").waitForExistence(timeout: 5))
        element("slots-cancel-\(running.id)").click()
        let confirm = element("slots-stop-confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "stopping a running job didn't ask first")
        confirm.click()
        let process = running.process
        _ = try await daemon.poll("the running job's owner to exit", timeout: .seconds(10)) { process.isRunning ? nil : true }
        XCTAssertTrue(element("slots-row-\(waiting.id)").waitForExistence(timeout: 5))
        waitUntilGone("slots-row-\(running.id)", timeout: 10)

        // The waiting job is still queued, now first with nothing ahead.
        let nothingAhead = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS 'Queued · 1st' AND NOT (label CONTAINS 'behind')"), object: row)
        XCTAssertEqual(XCTWaiter().wait(for: [nothingAhead], timeout: 10), .completed, "row label is \"\(row.label)\"")
    }

    /// The expanded card's "Slot settings…" link opens Settings on Build queue for the footer's host (#285).
    func testSlotSettingsLinkOpensTheBuildQueuePane() async throws {
        // `sessions[0]` is the project's home (its root, not a worktree).
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        _ = try daemon.enqueueSlot(worktree: try worktreePath(seed.sessions[1]), label: "build", admitted: true)
        launchApp()
        let queue = element("footer-queue")
        XCTAssertTrue(queue.waitForExistence(timeout: 20))
        XCTAssertFalse(element("build-queue-settings").exists, "the link shows while the card is collapsed")
        expandQueue(queue)
        clickInFooter("build-queue-settings")
        XCTAssertTrue(element("build-queue-pane").waitForExistence(timeout: 10), "the link didn't open Settings > Build queue")
        XCTAssertTrue(element("build-queue-shims").waitForExistence(timeout: 10))
    }
}
