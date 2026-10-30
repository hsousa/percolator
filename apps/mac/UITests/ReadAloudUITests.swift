import XCTest

/// Read aloud (#151). The app speaks through a silent synthesizer under `-UITesting`: "reading" lasts until stopped, or
/// for `-PercolatorSpeechSeconds` seconds.
final class ReadAloudUITests: PercolatorUITestCase {
    private func readAloudButton(in strip: XCUIElement) -> XCUIElement {
        strip.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'message-action-read-aloud-'")).firstMatch
    }

    private func waitForLabel(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate(format: "label == %@", label)
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    /// Hovers the reply until its toolbar shows and returns the read-aloud button.
    private func showReadAloud(under reply: XCUIElement, strip: XCUIElement) -> XCUIElement {
        reply.hover()
        XCTAssertTrue(waitForToolbar(strip, shown: true), "hovering the reply didn't show its toolbar")
        let button = readAloudButton(in: strip)
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no read-aloud button on the reply")
        return button
    }

    func testReadAloudTogglesAndStaysVisibleWhileReading() async throws {
        let (transcript, _, reply) = try await sendHelloAndWait()
        let strip = try toolbar(under: reply, in: transcript)
        let button = showReadAloud(under: reply, strip: strip)
        XCTAssertTrue(waitForLabel(button, "Read Aloud"))
        button.click()
        XCTAssertTrue(waitForLabel(button, "Stop Reading"), "the click didn't start reading")
        // Away from the row the toolbar stays while reading.
        element("composer-field").hover()
        // The fade must have had time to remove the button: it must never go away over a settle period.
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false OR hittable == false"), object: button)
        gone.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 2), .completed, "the read-aloud button hid while reading")
        button.click()
        XCTAssertTrue(waitForLabel(button, "Read Aloud"), "the second click didn't stop reading")
        // Negative control: once reading has stopped, hovering away does hide the toolbar again.
        element("composer-field").hover()
        XCTAssertTrue(waitForToolbar(strip, shown: false), "the toolbar stayed after reading stopped")
    }

    func testAPromptHasNoReadAloud() async throws {
        let (transcript, prompt, _) = try await sendHelloAndWait()
        let strip = try toolbar(under: prompt, in: transcript)
        prompt.hover()
        XCTAssertTrue(waitForToolbar(strip, shown: true))
        XCTAssertTrue(copyButton(in: strip).exists)
        XCTAssertFalse(readAloudButton(in: strip).exists, "a prompt offers read aloud")
    }

    func testReadingEndsByItself() async throws {
        // Long enough to see "Stop Reading" first (XCUITest's post-click idle wait can take a few seconds).
        let (transcript, _, reply) = try await sendHelloAndWait(extraArguments: ["-PercolatorSpeechSeconds", "8"])
        let strip = try toolbar(under: reply, in: transcript)
        let button = showReadAloud(under: reply, strip: strip)
        button.click()
        XCTAssertTrue(waitForLabel(button, "Stop Reading"), "the click didn't start reading")
        XCTAssertTrue(waitForLabel(button, "Read Aloud", timeout: 20), "reading never ended on its own")
    }

    func testSwitchingSessionsStopsReading() async throws {
        try installFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "other"])
        launchApp()
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("hello")
        element("composer-send").click()
        let transcript = app.scrollViews["transcript"].firstMatch
        let reply = transcript.staticTexts.matching(NSPredicate(format: "value CONTAINS 'Hello from Claude'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 20))
        let strip = try toolbar(under: reply, in: transcript)
        let button = showReadAloud(under: reply, strip: strip)
        button.click()
        XCTAssertTrue(waitForLabel(button, "Stop Reading"))
        element("session-row-other").click()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        element("session-row-main").click()
        XCTAssertTrue(reply.waitForExistence(timeout: 20))
        let again = try toolbar(under: reply, in: transcript)
        let backButton = showReadAloud(under: reply, strip: again)
        XCTAssertTrue(waitForLabel(backButton, "Read Aloud"), "switching sessions didn't stop reading")
    }
}
