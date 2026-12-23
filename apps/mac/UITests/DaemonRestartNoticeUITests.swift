import PercolatorProtocol
import XCTest

/// A daemon waiting to restart (#1248) is a notice above the regions (#1513): the window stays usable, its info button opens a popover
/// that names the busy session and retargets the hold, and Cancel gives the restart up. The fake `claude` keeps its first
/// turn running until interrupted (`installQueueFakeClaude`).
final class DaemonRestartNoticeUITests: PercolatorUITestCase {
    private func wait(_ element: XCUIElement, _ format: String, _ args: Any..., timeout: TimeInterval = 20) -> Bool {
        let predicate = NSPredicate(format: format, argumentArray: args)
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    func testAPendingRestartIsANoticeThatLetsWorkGoOn() async throws {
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
        let notice = element("daemon-restart-notice")
        XCTAssertTrue(notice.waitForExistence(timeout: 20), "no notice for the pending restart")
        XCTAssertFalse(element("connection-banner").exists, "a connection notice showed for a pending restart")
        XCTAssertTrue(field.isHittable, "the composer isn't usable while the restart waits")
        // Its own space above the cards: never over them, never across the sidebar.
        let workspace = element("workspace"), sidebarRow = element("session-row-main")
        XCTAssertLessThanOrEqual(notice.frame.maxY, workspace.frame.minY + 1, "notice \(notice.frame) over the workspace \(workspace.frame)")
        if sidebarRow.exists {
            XCTAssertGreaterThanOrEqual(notice.frame.minX, sidebarRow.frame.maxX, "notice \(notice.frame) across the sidebar")
        }

        // Restart Now on the card asks before it ends running work.
        element("daemon-restart-notice-now").click()
        let keep = element("daemon-restart-confirm-keep").waitForExistence(timeout: 3)
            ? element("daemon-restart-confirm-keep") : app.buttons["Keep Waiting"]
        XCTAssertTrue(keep.waitForExistence(timeout: 5), "Restart Now didn't ask")
        keep.click()
        XCTAssertTrue(element("composer-interrupt").exists, "Restart Now cut the turn without an answer")

        let details = element("daemon-restart-details")
        details.click()
        let popover = element("daemon-restart-popover")
        XCTAssertTrue(popover.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(popover.frame.minY, details.frame.maxY - 1, "popover \(popover.frame) not below Details \(details.frame)")
        XCTAssertTrue(popover.frame.minX < details.frame.maxX && popover.frame.maxX > details.frame.minX,
                      "popover \(popover.frame) not under Details \(details.frame)")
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

        // The actions are on the notice only.
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(wait(popover, "exists == false"), "Esc left the popover open")
        element("daemon-restart-notice-cancel").click()
        XCTAssertTrue(wait(notice, "exists == false"), "the notice stayed after Cancel")
        let gone = try await daemon.poll("the drain ended", timeout: .seconds(20)) { try await daemon.drain() == nil ? true : nil }
        XCTAssertTrue(gone)
        XCTAssertTrue(element("composer-interrupt").exists, "the running turn was cut")
    }

    /// The clash rules on screen (#1513): the more serious notice shows with the other behind "1 more"; a lost daemon's
    /// connection notice hides both.
    func testTwoNoticesShareOneCardAndALostDaemonHidesThem() async throws {
        try installQueueFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"], committedConfig: TrustUITests.config)
        launchApp()
        selectRootAgent()
        let trust = element("trust-banner"), restart = element("daemon-restart-notice")
        XCTAssertTrue(trust.waitForExistence(timeout: 20), "no trust notice")
        XCTAssertFalse(element("trust-banner-more").exists, "one notice offers more")
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("first")
        element("composer-send").click()
        XCTAssertTrue(element("composer-interrupt").waitForExistence(timeout: 20), "the first turn never started")

        try await daemon.requestRestartWhenIdle(holdNewWork: false)
        let more = element("trust-banner-more")
        XCTAssertTrue(more.waitForExistence(timeout: 20), "the second notice isn't counted")
        XCTAssertFalse(restart.exists, "both notices show before they are asked for")
        more.click()
        XCTAssertTrue(restart.waitForExistence(timeout: 10), "\"1 more\" didn't show the restart notice")
        XCTAssertGreaterThanOrEqual(restart.frame.minY, trust.frame.maxY - 1, "the less serious notice isn't below")
        more.click()
        XCTAssertTrue(wait(restart, "exists == false"), "\"Show less\" left the restart notice")

        daemon.kill()
        XCTAssertTrue(element("connection-banner").waitForExistence(timeout: 20), "no connection notice")
        XCTAssertTrue(wait(trust, "exists == false"), "the unreachable daemon's trust notice stayed")
    }
}
