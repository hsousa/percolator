import AppKit
import XCTest

/// `AskUserQuestion` with option previews and notes (#407), over the recorded `ask-question-preview` turn
/// (`installQuestionFakeClaude`): the card's preview pane follows the hovered option, a digit picks, ↩ in Notes submits,
/// Claude receives `answers` + `annotations`, and the answered card (answer, notes, preview) shows live and again after
/// the daemon rebuilt the conversation from Claude's transcript (daemon restart + app relaunch).
final class AgentQuestionUITests: PercolatorUITestCase {
    private static let notes = "Keep the spacing tight"

    /// Running in a virtual machine (the VM lane): the hypervisor's flag.
    private static let inVirtualMachine: Bool = {
        var present: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.hv_vmm_present", &present, &size, nil, 0) == 0 && present == 1
    }()

    private func send(_ text: String) {
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText(text)
        element("composer-send").click()
    }

    /// A drawn transcript region (#742: the answered card) reads its text as its value, a SwiftUI one as its label.
    private func waitForText(_ element: XCUIElement, containing text: String, timeout: TimeInterval = 10) {
        let match = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text),
                                              object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [match], timeout: timeout), .completed,
                       "\(element.identifier) reads \"\(element.label)\" / \"\(String(describing: element.value))\"")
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
        waitForText(element("answered-answer-\(toolUseID)-0"), containing: "Stacked")
        waitForText(element("answered-notes-\(toolUseID)-0"), containing: Self.notes)
        let toggle = element("answered-preview-toggle-\(toolUseID)-0")
        XCTAssertTrue(toggle.exists, "no preview disclosure")
        toggle.click()
        let preview = element("answered-preview-\(toolUseID)-0")
        XCTAssertTrue(preview.waitForExistence(timeout: 5), "the preview didn't open")
        waitForText(preview, containing: "Body text and details")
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
        // #770: in the UI-test VM a hover over an option never reaches it (the local lane checks it).
        if !Self.inVirtualMachine {
            element("question-option-0-1").hover()
            waitForLabel(pane, containing: "Details")
        }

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

    /// #594: answers in progress outlive the card's view. Question 1 answered, on question 2 with notes typed, another
    /// session shown and this one again: still question 2, the notes, and question 1's pick.
    /// The card's "N of M" (a static text: XCUITest may give its text as the value, the label empty).
    private func waitForProgress(_ text: String) {
        let progress = element("question-progress")
        let match = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text), object: progress)
        XCTAssertEqual(XCTWaiter().wait(for: [match], timeout: 10), .completed, "progress is \"\(progress.label)\" / \(String(describing: progress.value))")
    }

    func testAPartialAnswerSurvivesSwitchingSessions() async throws {
        try installQuestionFakeClaude(secondQuestion: true)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "work"])
        launchApp()
        selectHomeAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        send("ask me")

        let stacked = element("question-option-0-0")
        XCTAssertTrue(stacked.waitForExistence(timeout: 20), "no question card")
        waitForProgress("1 of 2")
        stacked.click()
        element("question-next").click()
        waitForProgress("2 of 2")
        let notes = element("question-notes-1")
        XCTAssertTrue(notes.waitForExistence(timeout: 5), "question 2 has no notes field")
        notes.click()
        notes.typeText("half done")

        let work = element("session-row-work")
        XCTAssertTrue(work.waitForExistence(timeout: 10), "no row for work")
        work.click()
        waitUntilGone("question-card")
        selectHomeAgent(timeout: 20)

        XCTAssertTrue(element("question-card").waitForExistence(timeout: 10), "the question card didn't come back")
        waitForProgress("2 of 2")
        let kept = element("question-notes-1")
        XCTAssertTrue(kept.waitForExistence(timeout: 5), "not on question 2")
        XCTAssertEqual(kept.value as? String, "half done", "the notes were lost")
        element("question-previous").click()
        waitForProgress("1 of 2")
        element("question-notes-0").hover()
        assertPicked(pane: element("question-preview"))
    }

    /// A ~600-character question (#583) is never cut to "…": its text is as tall as the whole question laid out at its
    /// width, the card stays inside its window (scrolling its body when too tall), and Skip, Submit and the composer stay
    /// reachable: Skip answers.
    func testALongQuestionShowsInFullAndKeepsTheCardsButtonsReachable() async throws {
        let sentence = "The JSON project can express everything the YAML one does, and a full Debug build from a hand-edited "
            + "project with a synchronized Sources folder succeeds. "
        let question = String(repeating: sentence, count: 4) + "Adopt it?"
        XCTAssertGreaterThanOrEqual(question.count, 600)
        try installQuestionFakeClaude(question: question)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHomeAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        send("ask me")

        let text = element("question-text-0")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "no question text")
        let frames = [
            "agent-surface", "question-card", "question-text-0", "question-preview", "question-notes-0", "question-skip",
            "question-submit", "composer-field",
        ]
            .map { "\($0) \(element($0).exists ? "\(element($0).frame)" : "missing")" }.joined(separator: ", ")
            + ", window \(app.windows.firstMatch.frame)"
        // A long question must not widen the card past its window (a scroll view's ideal width is its content's).
        XCTAssertLessThanOrEqual(element("question-card").frame.maxX, app.windows.firstMatch.frame.maxX + 1, "card overflows: \(frames)")
        let needed = (question as NSString).boundingRect(
            with: NSSize(width: text.frame.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin],
            // The card's question font (`TranscriptType.prose` semibold, 14 pt since #660); `.headline` is another size
            // in the VM and asked for more height than the text needs (#766).
            attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold)]
        ).height
        XCTAssertGreaterThanOrEqual(text.frame.height, needed * 0.9, "question is shorter than its text (\(needed)): \(frames)")
        XCTAssertTrue(element("question-submit").isHittable, "Submit is out of reach: \(frames)")
        XCTAssertTrue(element("composer-field").isHittable, "the composer is out of reach: \(frames)")
        let skip = element("question-skip")
        XCTAssertTrue(skip.isHittable, "Skip is out of reach: \(frames)")
        skip.click()
        let skipped = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in FileManager.default.fileExists(atPath: self.questionAnswerFile.path) }, object: nil)
        let result = await XCTWaiter().fulfillment(of: [skipped], timeout: 20)
        XCTAssertEqual(result, .completed, "Skip sent no answer")
    }
}
