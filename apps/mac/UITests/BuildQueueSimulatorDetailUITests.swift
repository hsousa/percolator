import PercolatorProtocol
import XCTest

/// A booted simulator's popover (#1308) over `FakeSimulator`'s two booted devices, both outside Percolator.
final class BuildQueueSimulatorDetailUITests: PercolatorUITestCase {
    override func makeDaemon() throws -> TestDaemon { try TestDaemon(simulators: true) }

    func testClickingASimulatorRowOpensItsDetailWithShutDown() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()

        let queue = element("footer-queue")
        XCTAssertTrue(queue.waitForExistence(timeout: 30))
        if (queue.value as? String) != "Expanded" { queue.click() }
        let row = element("build-queue-sim-\(FakeSimulator.booted)")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.click()

        let title = element("slot-simulator-title")
        XCTAssertTrue(title.waitForExistence(timeout: 10), "clicking the row didn't open its detail")
        XCTAssertEqual(text(title), "iPhone 17 Pro")
        XCTAssertTrue(element("slot-simulator-shutdown").exists)
        XCTAssertTrue(element("slot-simulator-picture").waitForExistence(timeout: 15), "no still of the screen")
        XCTAssertEqual(text(element("slot-simulator-app")), "com.example.game (foreground)")
        XCTAssertFalse(element("slot-simulator-session").exists, "an outside device has no session")
        XCTAssertFalse(element("slot-simulator-open-session").exists, "an outside device has nothing to open")
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "simulator-popover"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        element("slot-simulator-keep").click()
        let keptBy = element("slot-simulator-kept-by")
        XCTAssertTrue(keptBy.waitForExistence(timeout: 15), "keeping didn't show who keeps it")
        XCTAssertEqual(text(keptBy), "Kept by you")

        element("slot-simulator-shutdown").click()
        XCTAssertTrue(element("sim-shutdown-confirm").waitForExistence(timeout: 5), "shutting down didn't ask first")
        element("sim-shutdown-confirm").click()
        waitUntilGone("build-queue-sim-\(FakeSimulator.booted)", timeout: 30)
        XCTAssertEqual(try daemon.fakeSimulatorValue(FakeSimulator.booted, "state"), "Shutdown")
    }

    /// The popover closes itself when its device leaves the inventory.
    func testTheDetailClosesWhenTheDeviceGoes() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()

        let queue = element("footer-queue")
        XCTAssertTrue(queue.waitForExistence(timeout: 30))
        if (queue.value as? String) != "Expanded" { queue.click() }
        let row = element("build-queue-sim-\(FakeSimulator.duo)")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.click()
        XCTAssertTrue(element("slot-simulator-title").waitForExistence(timeout: 10))

        try daemon.shutDownFakeSimulator(FakeSimulator.duo)
        waitUntilGone("slot-simulator-title", timeout: 30)
    }

    private func text(_ element: XCUIElement) -> String {
        (element.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? element.label
    }
}
