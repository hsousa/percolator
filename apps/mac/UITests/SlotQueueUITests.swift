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

    func testTheQueueShowsInTheSidebarToolbarAndStatusBarAndRunsNextAndCancels() async throws {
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

        // The toolbar button counts the queue and opens it.
        let button = element("toolbar-slots")
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.click()
        XCTAssertTrue(element("slots-popover").waitForExistence(timeout: 5))
        XCTAssertTrue(element("slots-row-\(running.id)").waitForExistence(timeout: 5))
        XCTAssertTrue(element("slots-row-\(waiting.id)").exists)
        XCTAssertTrue(element("slots-pool-xcode").exists)
        // A running job has no Run next.
        XCTAssertFalse(element("slots-run-next-\(running.id)").exists)

        // Run next: the daemon writes the pool's priority for the session's worktree.
        element("slots-run-next-\(waiting.id)").click()
        let worktreeName = (featurePath as NSString).lastPathComponent
        _ = try await daemon.poll("the priority file", timeout: .seconds(10)) {
            self.daemon.slotPriority().flatMap { $0.contains(worktreeName) ? $0 : nil }
        }

        // Cancelling a running job closes the popover and asks first, from the toolbar button; confirming stops its
        // owner, and the job leaves the queue.
        XCTAssertTrue(element("slots-popover").exists, "Run next closed the popover")
        element("slots-cancel-\(running.id)").click()
        let confirm = element("slots-stop-confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "stopping a running job didn't ask first")
        waitUntilGone("slots-popover", timeout: 5)
        confirm.click()
        let process = running.process
        _ = try await daemon.poll("the running job's owner to exit", timeout: .seconds(10)) { process.isRunning ? nil : true }
        button.click()
        XCTAssertTrue(element("slots-popover").waitForExistence(timeout: 5))
        XCTAssertTrue(element("slots-row-\(waiting.id)").waitForExistence(timeout: 5))
        waitUntilGone("slots-row-\(running.id)", timeout: 10)

        // The waiting job is still queued, now first with nothing ahead.
        app.typeKey(.escape, modifierFlags: [])
        let nothingAhead = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS 'Queued · 1st' AND NOT (label CONTAINS 'behind')"), object: row)
        XCTAssertEqual(XCTWaiter().wait(for: [nothingAhead], timeout: 10), .completed, "row label is \"\(row.label)\"")
    }
}
