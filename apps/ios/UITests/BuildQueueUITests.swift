import XCTest

/// The build queue on iOS (#708) against a fixture daemon with one running job (`FixtureSpec.slotJob`, in the home
/// session's checkout): the bottom bar's ⚒ opens the Build Queue sheet, the job's row pushes its timeline (title,
/// status, output; Events behind the compact switch), Recent runs opens the same timeline, and Show Session closes the
/// sheet on the job's session.
final class BuildQueueUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func waitFor(_ element: XCUIElement, containing text: String, timeout: TimeInterval = 15) {
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        let found = XCTWaiter().wait(for: [expectation(for: predicate, evaluatedWith: element)], timeout: timeout)
        XCTAssertEqual(found, .completed, "\(element.identifier) is \"\(element.label)\", not \"\(text)\"")
    }

    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 where !element.waitForExistence(timeout: 3) || !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
    }

    private func outputLine(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        element(app, "slot-job-output").staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@", text, text)).firstMatch
    }

    func testTheQueueOpensAJobsTimelineFromItsRowAndFromRecentRuns() async throws {
        let fixture = try await startFixture(FixtureSpec(
            project: "demo", sessions: ["main"], slotJob: .init(label: "build", lines: ["Compiling Feature.swift"])))
        let jobID = try XCTUnwrap(fixture.slotJobID)
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "session-row-demo").waitForExistence(timeout: 30))

        // The bottom bar's queue button, once the host reports its pools.
        let button = element(app, "shell.buildQueue")
        XCTAssertTrue(button.waitForExistence(timeout: 20), app.debugDescription)
        button.tap()
        XCTAssertTrue(element(app, "build-queue-sheet").waitForExistence(timeout: 10), app.debugDescription)
        waitFor(element(app, "build-queue-summary"), containing: "1 running")

        // The job's row pushes its timeline.
        let row = element(app, "slots-row-\(jobID)")
        XCTAssertTrue(row.waitForExistence(timeout: 15), app.debugDescription)
        row.tap()
        XCTAssertTrue(element(app, "slot-job-window").waitForExistence(timeout: 10), app.debugDescription)
        waitFor(element(app, "slot-job-title"), containing: "build")
        waitFor(element(app, "slot-job-status"), containing: "Running")
        XCTAssertTrue(outputLine(app, "Compiling Feature.swift").waitForExistence(timeout: 10), app.debugDescription)
        // A running job in a live queue: Stop and its session.
        XCTAssertTrue(element(app, "slot-job-stop").exists)
        XCTAssertTrue(element(app, "slot-job-show-session").exists)

        // iPhone width: Events behind the switch.
        XCTAssertFalse(element(app, "slot-job-events").exists, "the events show beside the output only where both fit")
        element(app, "slot-job-pane").buttons["Events"].tap()
        XCTAssertTrue(element(app, "slot-job-events").waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(element(app, "slot-job-event-1").exists, "the admitted event")

        // Back: Recent runs lists the run and opens the same timeline.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let run = element(app, "build-queue-run-\(jobID)")
        // Below the fixture's booted simulators: the list builds the row only once scrolled to.
        scrollTo(run, in: app)
        run.tap()
        waitFor(element(app, "slot-job-title"), containing: "build")
        // Pushed as the first one popped (#1280): still following once the push settled (a stray disappear, #1194, would
        // drop the timeline).
        let window = element(app, "slot-job-window")
        XCTAssertTrue(window.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(window.waitForNonExistence(timeout: 3), "the timeline went while on screen")

        // Show Session: the sheet closes on the job's session.
        element(app, "slot-job-show-session").tap()
        XCTAssertTrue(element(app, "build-queue-sheet").waitForNonExistence(timeout: 10))
        let detail = element(app, "session.detail")
        XCTAssertTrue(detail.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(detail.label, "demo")
    }

    /// A booted simulator's page (#1308) over the fixture's fake devices (outside Percolator): its still and Shut Down,
    /// and Done closes the sheet.
    func testTappingASimulatorPushesItsPage() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo", sessions: ["main"]))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "session-row-demo").waitForExistence(timeout: 30))
        let button = element(app, "shell.buildQueue")
        XCTAssertTrue(button.waitForExistence(timeout: 20), app.debugDescription)
        button.tap()

        let row = element(app, "build-queue-sim-6F1D2B3A-0000-4000-8000-0000000000B1")
        XCTAssertTrue(row.waitForExistence(timeout: 20), app.debugDescription)
        row.tap()
        waitFor(element(app, "slot-simulator-title"), containing: "iPhone 17 Pro")
        XCTAssertTrue(element(app, "slot-simulator-picture").waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(element(app, "slot-simulator-open-session").exists, "an outside device has nothing to open")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "simulator-page"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        scrollTo(element(app, "slot-simulator-shutdown"), in: app)
        element(app, "slot-simulator-shutdown").tap()
        XCTAssertTrue(element(app, "sim-shutdown-confirm").waitForExistence(timeout: 5), "shutting down didn't ask first")
        // Confirmed: the device leaves the inventory and its page closes.
        element(app, "sim-shutdown-confirm").tap()
        XCTAssertTrue(element(app, "slot-simulator-title").waitForNonExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(element(app, "build-queue-sheet").exists)
    }
}
