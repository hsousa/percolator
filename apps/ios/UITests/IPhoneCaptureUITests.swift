import XCTest

/// The website's and App Store's iPhone captures (#1185), run by `scripts/capture-marketing.sh` only
/// (`TEST_RUNNER_PERCOLATOR_CAPTURE=1`; skipped in the UI lane). The demo (#485, #1183: the shared demo world) with its
/// bar hidden (`-PercolatorDemoScreenshot`), in light and dark; each state is attached as `ios-<state>-<appearance>.png`
/// (kept on success). The harness sets this simulator's status bar (9:41) and appearance (`look`).
@MainActor
final class IPhoneCaptureUITests: XCTestCase {
    private var harness: HarnessClient!
    private var udid = ""

    override func setUp() async throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        guard environment["PERCOLATOR_CAPTURE"] == "1" else {
            throw XCTSkip("iPhone captures run only from scripts/capture-marketing.sh")
        }
        harness = try HarnessClient()
        udid = try XCTUnwrap(environment["SIMULATOR_UDID"], "not in a simulator")
    }

    override func tearDown() async throws {
        // The checkout's private simulator back to light with its real status bar.
        if let harness { try? await harness.look(udid: udid, appearance: "light", clearsStatusBar: true) }
    }

    func testCaptureEveryState() async throws {
        for appearance in ["light", "dark"] {
            try await harness.look(udid: udid, appearance: appearance)

            var app = launch()
            XCTAssertTrue(element(app, "session-row-Raise the Honk Limit to 11").waitForExistence(timeout: 20), app.debugDescription)
            settle(2)
            capture("sessions", appearance)
            app.terminate()

            // One launch per session: a fresh demo shows each one's turn and waiting card as first opened.
            app = launch()
            open(app, "Shame the Snooze Button")
            XCTAssertTrue(element(app, "approval-allow").waitForExistence(timeout: 15), app.debugDescription)
            settle(1)
            capture("approval", appearance)
            app.terminate()

            app = launch()
            open(app, "Raise the Honk Limit to 11")
            XCTAssertTrue(element(app, "transcript").waitForExistence(timeout: 15), app.debugDescription)
            settle(2)
            capture("agent", appearance)
            app.terminate()

            app = launch()
            open(app, "Lost Pigeon Delivery Limits")
            XCTAssertTrue(element(app, "transcript").waitForExistence(timeout: 15), app.debugDescription)
            settle(3)
            capture("question", appearance)
            app.terminate()
        }
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        // No `-UITesting`: its size-class overlay would be in the shots; the demo needs no harness daemon.
        app.launchArguments = ["-PercolatorDemo", "-PercolatorDemoScreenshot"]
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func open(_ app: XCUIApplication, _ session: String) {
        let row = element(app, "session-row-\(session)")
        XCTAssertTrue(row.waitForExistence(timeout: 20), app.debugDescription)
        row.tap()
    }

    /// Lets transitions and the transcript's layout reach a still frame. A capture has nothing to poll for.
    private func settle(_ seconds: TimeInterval) {
        _ = XCTWaiter().wait(for: [XCTestExpectation(description: "settle")], timeout: seconds)
    }

    private func capture(_ state: String, _ appearance: String) {
        let attachment = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = "ios-\(state)-\(appearance).png"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
