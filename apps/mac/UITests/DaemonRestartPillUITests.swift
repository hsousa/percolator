import PercolatorProtocol
import XCTest

/// A daemon waiting to restart (#1248) shows as a toolbar pill, never a banner: the window stays usable, the popover
/// names the busy session and retargets the hold, and Cancel gives the restart up. The fake `claude` keeps its first
/// turn running until interrupted (`installQueueFakeClaude`).
final class DaemonRestartPillUITests: PercolatorUITestCase {
    private func wait(_ element: XCUIElement, _ format: String, _ args: Any..., timeout: TimeInterval = 20) -> Bool {
        let predicate = NSPredicate(format: format, argumentArray: args)
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    func testAPendingRestartIsAPillThatLetsWorkGoOn() async throws {
        try installQueueFakeClaude()
        let seeded = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent()
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("first")
        element("composer-send").click()
        XCTAssertTrue(element("composer-interrupt").waitForExistence(timeout: 20), "the first turn never started")

        try await daemon.requestRestartWhenIdle(holdNewWork: false)
        let pill = element("daemon-restart-pill")
        XCTAssertTrue(wait(pill, "label == %@", "Restart pending · 1 busy"), "pill: '\(pill.label)'")
        XCTAssertFalse(element("connection-banner").exists, "a banner showed for a pending restart")
        XCTAssertTrue(field.isHittable, "the composer isn't usable while the restart waits")

        pill.click()
        let popover = element("daemon-restart-popover")
        XCTAssertTrue(popover.waitForExistence(timeout: 10))
        // It hangs from the detail column's anchor, not the pill: still under the pill.
        XCTAssertGreaterThanOrEqual(popover.frame.minY, pill.frame.maxY - 1, "popover \(popover.frame) not below the pill \(pill.frame)")
        XCTAssertTrue(popover.frame.minX < pill.frame.maxX && popover.frame.maxX > pill.frame.minX,
                      "popover \(popover.frame) not under the pill \(pill.frame)")
        let session = seeded.root
        XCTAssertTrue(element("daemon-restart-open-\(session.id.local)").exists, "the busy session isn't listed")
        XCTAssertTrue(element("daemon-restart-stop-\(session.id.local)").exists, "no Stop for the running turn")
        // Hold new prompts: the daemon's drain holds from now on.
        let hold = element("daemon-restart-hold")
        XCTAssertTrue(wait(hold, "value == 0"))
        hold.click()
        let held = try await daemon.poll("the drain holds", timeout: .seconds(20)) { try await daemon.drain()?.holdsNewWork == true ? true : nil }
        XCTAssertTrue(held)
        XCTAssertTrue(wait(hold, "value == 1"), "the toggle never showed the daemon's hold\n\(app.debugDescription)")

        element("daemon-restart-cancel").click()
        XCTAssertTrue(wait(pill, "exists == false"), "the pill stayed after Cancel")
        let gone = try await daemon.poll("the drain ended", timeout: .seconds(20)) { try await daemon.drain() == nil ? true : nil }
        XCTAssertTrue(gone)
        XCTAssertTrue(element("composer-interrupt").exists, "the running turn was cut")
    }
}
