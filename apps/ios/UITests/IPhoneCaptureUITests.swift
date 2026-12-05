import XCTest

/// The website's and App Store's iPhone captures (#1185), run by `scripts/capture-marketing.sh` only
/// (`TEST_RUNNER_PERCOLATOR_CAPTURE=1`; skipped in the UI lane). The demo (#485, #1183: the shared demo world) with its
/// bar hidden (`-PercolatorDemoScreenshot`), in light and dark; each state is attached as `ios-<state>-<appearance>.png`
/// (kept on success). The harness sets this simulator's status bar (9:41) and appearance (`look`) and posts its real
/// pushes (`push`, #1214).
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
            // #1214: a real approval push over the list, pressed and held: iOS's own expanded notification with the
            // actions the app registers (Allow, Deny, Reply), never a recreation.
            try await captureApprovalNotification(app, appearance)
            app.terminate()

            // One launch for every session (#1194: a waiting card shows opened after another session too).
            app = launch()
            open(app, "Shame the Snooze Button")
            XCTAssertTrue(element(app, "approval-allow").waitForExistence(timeout: 15), app.debugDescription)
            settle(1)
            capture("approval", appearance)
            back(app)

            open(app, "Raise the Honk Limit to 11")
            XCTAssertTrue(element(app, "transcript").waitForExistence(timeout: 15), app.debugDescription)
            settle(2)
            capture("agent", appearance)
            back(app)

            open(app, "Lost Pigeon Delivery Limits")
            XCTAssertTrue(element(app, "question-card").waitForExistence(timeout: 15), app.debugDescription)
            settle(3)
            capture("question", appearance)
            app.terminate()
        }
    }

    /// The Debug flavor's id (`Config/Flavor.xcconfig`): the capture run builds Debug.
    private static let bundleID = "com.butitworks.percolator.ios.debug"

    /// The approval push in the daemon's words (`NotificationText`: "<host> · <project> · <session>", "Approval needed:
    /// <tool> · <detail>") for the demo's waiting session, category `approval` (`NotificationCategories`).
    private func captureApprovalNotification(_ app: XCUIApplication, _ appearance: String) async throws {
        allowNotifications(app)
        try await harness.push(
            udid: udid, bundleID: Self.bundleID, title: "Demo · Goose Alarm · Shame the Snooze Button",
            body: "Approval needed: Bash · git push origin shame-the-snooze-button", category: "approval",
            threadID: "capture-approval-\(appearance)")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Shame the Snooze Button")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 15), springboard.debugDescription)
        banner.press(forDuration: 1.2)
        XCTAssertTrue(springboard.buttons["Allow"].waitForExistence(timeout: 10), springboard.debugDescription)
        settle(1.5)
        capture("approval-notification", appearance)
        // Closes the expanded notification (the next launch starts clean).
        XCUIDevice.shared.press(.home)
    }

    /// Notifications allowed once per simulator (Settings ▸ Notifications, then the system prompt): a push to an app
    /// that wasn't allowed shows nothing.
    private func allowNotifications(_ app: XCUIApplication) {
        element(app, "shell.settings").tap()
        let action = element(app, "settings.notifications.action")
        XCTAssertTrue(action.waitForExistence(timeout: 10), app.debugDescription)
        if action.label == "Allow Notifications" {
            action.tap()
            let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
            XCTAssertTrue(allow.waitForExistence(timeout: 10))
            allow.tap()
        }
        element(app, "settings.done").tap()
        settle(1)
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

    /// Back to the sessions list (the pushed detail pops).
    private func back(_ app: XCUIApplication) {
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(element(app, "sessions.list").waitForExistence(timeout: 10), app.debugDescription)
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
