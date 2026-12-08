import PercolatorProtocol
import XCTest

/// Booted simulators in the build queue (ADR 0044) over `FakeSimulator`'s two booted devices, which xcslot's registry
/// doesn't know: both are outside Percolator, so Shut Down asks first.
final class BuildQueueSimulatorUITests: PercolatorUITestCase {
    override func makeDaemon() throws -> TestDaemon { try TestDaemon(simulators: true) }

    func testBootedSimulatorsShowInTheCardAndShutDownAsksFirst() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()

        let queue = element("footer-queue")
        XCTAssertTrue(queue.waitForExistence(timeout: 30), "the card doesn't show with only simulators booted")
        if (queue.value as? String) != "Expanded" { queue.click() }
        let row = element("build-queue-sim-\(FakeSimulator.booted)")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        XCTAssertTrue(row.label.hasPrefix("iPhone 17 Pro, outside Percolator, Outside"), "row label: \(row.label)")
        XCTAssertTrue(element("build-queue-sim-\(FakeSimulator.duo)").exists)
        XCTAssertFalse(element("build-queue-sim-\(FakeSimulator.off)").exists, "a shut down device is listed")
        let meter = element("build-queue-sim-meter")
        XCTAssertTrue(meter.label.hasPrefix("Simulators, 2 booted"), "meter label: \(meter.label)")

        row.hover()
        let shutDown = element("build-queue-sim-shutdown-\(FakeSimulator.booted)")
        XCTAssertTrue(shutDown.waitForExistence(timeout: 5), "hover didn't reveal Shut Down")
        shutDown.click()
        XCTAssertTrue(element("sim-shutdown-confirm").waitForExistence(timeout: 5), "shutting down didn't ask first")
        element("sim-shutdown-cancel").click()
        waitUntilGone("sim-shutdown-confirm", timeout: 5)
        XCTAssertTrue(row.exists, "declining removed the simulator")
        XCTAssertNil(try daemon.fakeSimulatorValue(FakeSimulator.booted, "state"), "declining shut it down")
    }
}
