import XCTest

/// `AskUserQuestion` with option previews and notes (#407), over the recorded `ask-question-preview` turn
/// (`installQuestionFakeClaude`): the card's preview pane follows the hovered option, a digit picks, ↩ in Notes submits,
/// Claude receives `answers` + `annotations`, and the answered card (answer, notes, preview) shows live and again after
/// the daemon rebuilt the conversation from Claude's transcript (daemon restart + app relaunch).
final class AgentQuestionUITests: PercolatorUITestCase {
    private static let notes = "Keep the spacing tight"

    private func send(_ text: String) {
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText(text)
        element("composer-send").click()
    }

    private func waitForLabel(_ element: XCUIElement, containing text: String, timeout: TimeInterval = 10) {
        let match = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [match], timeout: timeout), .completed, "\(element.identifier) label is \"\(element.label)\"")
    }

    /// The pick shows as the chosen option's preview in the pane (an added `.isSelected` trait may not reach XCUITest on a
    /// button); on failure says where keyboard focus was.
    private func assertPicked(pane: XCUIElement) {
        let picked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'Body text and details'"), object: pane)
        guard XCTWaiter().wait(for: [picked], timeout: 5) != .completed else { return }
        let cardFocused = element("question-card").value(forKey: "hasKeyboardFocus") as? Bool
        XCTFail("1 didn't pick Stacked: pane \"\(pane.label)\", card focused \(String(describing: cardFocused))")
    }

    private func assertAnsweredCard(_ toolUseID: String, timeout: TimeInterval = 20) {
        let card = element("answered-questions-\(toolUseID)")
        XCTAssertTrue(card.waitForExistence(timeout: timeout), "no answered card")
        waitForLabel(element("answered-answer-\(toolUseID)-0"), containing: "Stacked")
        waitForLabel(element("answered-notes-\(toolUseID)-0"), containing: Self.notes)
        let toggle = element("answered-preview-toggle-\(toolUseID)-0")
        XCTAssertTrue(toggle.exists, "no preview disclosure")
        toggle.click()
        let preview = element("answered-preview-\(toolUseID)-0")
        XCTAssertTrue(preview.waitForExistence(timeout: 5), "the preview didn't open")
        waitForLabel(preview, containing: "Body text and details")
    }

    func testAQuestionWithPreviewsAndNotesRoundTripsAndItsAnsweredCardSurvivesARebuild() async throws {
        let toolUseID = try installQuestionFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHomeAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        send("ask me")

        let stacked = element("question-option-0-0")
        XCTAssertTrue(stacked.waitForExistence(timeout: 20), "no question card")
        let pane = element("question-preview")
        XCTAssertTrue(pane.exists, "no preview pane")
        waitForLabel(pane, containing: "Hover or pick")
        element("question-option-0-1").hover()
        waitForLabel(pane, containing: "Details")

        // A digit picks with no click (the composer let go of the keys); with the pointer off the options the pane shows
        // the chosen option's preview.
        element("question-notes-0").hover()
        app.typeKey("1", modifierFlags: [])
        assertPicked(pane: pane)

        let notes = element("question-notes-0")
        notes.click()
        notes.typeText(Self.notes)
        notes.typeKey(.return, modifierFlags: [])

        let arrived = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in FileManager.default.fileExists(atPath: self.questionAnswerFile.path) }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [arrived], timeout: 20), .completed, "↩ in Notes sent no answer")
        let sent = try JSONSerialization.jsonObject(with: Data(contentsOf: questionAnswerFile)) as? [String: Any]
        let updated = ((sent?["response"] as? [String: Any])?["response"] as? [String: Any])?["updatedInput"] as? [String: Any]
        let question = "Which card layout do you prefer?"
        XCTAssertEqual((updated?["answers"] as? [String: String])?[question], "Stacked")
        let annotation = (updated?["annotations"] as? [String: Any])?[question] as? [String: String]
        XCTAssertEqual(annotation?["notes"], Self.notes)
        XCTAssertTrue(annotation?["preview"]?.contains("Body text and details") == true, "annotation: \(String(describing: annotation))")
        waitUntilGone("question-option-0-0")

        assertAnsweredCard(toolUseID)

        // Rebuilt from Claude's transcript: the daemon restarts (forgetting the live conversation) and the app relaunches.
        app.terminate()
        daemon.kill()
        try await daemon.start()
        launchApp()
        selectHomeAgent(timeout: 20)
        assertAnsweredCard(toolUseID, timeout: 30)
    }
}
