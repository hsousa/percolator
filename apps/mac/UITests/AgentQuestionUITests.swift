import AppKit
import XCTest

/// `AskUserQuestion` inline in the transcript (#407, #939), over the recorded `ask-question-preview` turn
/// (`installQuestionFakeClaude`): the card is the transcript's last row (a hosted cell), its preview pane follows the
/// hovered option, a digit picks, "Add note" opens the note and ↩ in it submits, Claude receives `answers` +
/// `annotations`, and the card becomes its record (answer, note; expanded, the read-only card with the preview), live and
/// again after the daemon rebuilt the conversation from Claude's transcript (daemon restart + app relaunch).
final class AgentQuestionUITests: PercolatorUITestCase {
    private static let notes = "Keep the spacing tight"

    private var transcript: XCUIElement { app.scrollViews["transcript"].firstMatch }

    /// An element inside the transcript.
    private func inTranscript(_ identifier: String) -> XCUIElement {
        transcript.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func send(_ text: String) {
        typeInComposer(text)
        element("composer-send").click()
    }

    private func typeInComposer(_ text: String) {
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText(text)
    }

    /// A drawn transcript region (#742: the answered card) reads its text as its value, a SwiftUI one as its label. A drawn
    /// container (the record) holds its text in its first static text.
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

    /// A digit acts only after a quiet second since the card appeared or saw a key (#848), so an early press is dropped:
    /// press again, each wait outlasting the quiet. Submit enabling is the proof of a pick (the pane also shows an option
    /// the pointer merely crossed).
    private func pressOneUntilPicked() {
        let submit = element("question-submit")
        for _ in 0..<5 {
            app.typeKey("1", modifierFlags: [])
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: submit)
            if XCTWaiter().wait(for: [enabled], timeout: 2) == .completed { return }
        }
        XCTFail("1 picked nothing; the composer reads \(String(describing: element("composer-field").value))")
    }

    /// The pick shows as the chosen option's preview in the pane (an added `.isSelected` trait may not reach XCUITest on a
    /// button); on failure says where keyboard focus was.
    private func assertPicked(pane: XCUIElement) {
        let picked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'Body text and details'"), object: pane)
        guard XCTWaiter().wait(for: [picked], timeout: 5) != .completed else { return }
        let cardFocused = element("question-card").value(forKey: "hasKeyboardFocus") as? Bool
        XCTFail("1 didn't pick Stacked: pane \"\(pane.label)\", card focused \(String(describing: cardFocused))")
    }

    /// The answered record: ✓ Answered, ↳ Stacked, the note; Show question expands it to the read-only card holding the
    /// sent preview.
    private func assertAnsweredRecord(_ toolUseID: String, timeout: TimeInterval = 20) {
        let record = inTranscript("question-record-\(toolUseID)")
        XCTAssertTrue(record.waitForExistence(timeout: timeout), "no answered record")
        waitForText(record.staticTexts.firstMatch, containing: "Answered")
        waitForText(element("answered-answer-\(toolUseID)-0"), containing: "Stacked")
        waitForText(element("answered-notes-\(toolUseID)-0"), containing: Self.notes)
        let toggle = element("question-record-toggle-\(toolUseID)")
        XCTAssertTrue(toggle.exists, "no Show question")
        toggle.click()
        XCTAssertTrue(element("record-question-\(toolUseID)-0").waitForExistence(timeout: 5), "the record didn't expand")
        waitForText(element("record-option-\(toolUseID)-0-0"), containing: "Stacked")
        let preview = element("answered-preview-\(toolUseID)-0")
        XCTAssertTrue(preview.waitForExistence(timeout: 5), "the expanded record has no preview")
        waitForText(preview, containing: "Body text and details")
    }

    /// The answer file the fake writes once the daemon answered its `can_use_tool`.
    private func waitForAnswerFile(_ what: String) async {
        let arrived = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in FileManager.default.fileExists(atPath: self.questionAnswerFile.path) }, object: nil)
        let result = await XCTWaiter().fulfillment(of: [arrived], timeout: 20)
        XCTAssertEqual(result, .completed, "\(what) sent no answer")
    }

    func testAQuestionAnsweredInlineRoundTripsAndItsRecordSurvivesARebuild() async throws {
        let toolUseID = try installQuestionFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        // A card arriving within a second of typing leaves the keys in the composer (#848), and the fake asks at once:
        // let that second pass before sending. Not a wait for anything observable.
        typeInComposer("ask me")
        try await Task.sleep(for: .seconds(1.5))
        element("composer-send").click()

        // The card is a transcript row now, not pinned over the composer.
        let stacked = inTranscript("question-option-0-0")
        XCTAssertTrue(stacked.waitForExistence(timeout: 20), "no question card in the transcript")
        waitForText(inTranscript("question-text-0"), containing: "Which card layout")
        let pane = element("question-preview")
        XCTAssertTrue(pane.exists, "no preview pane")
        waitForLabel(pane, containing: "Hover or pick")
        element("question-option-0-1").hover()
        waitForLabel(pane, containing: "Details")

        // A digit picks with no click (the composer let go of the keys); with the pointer off the options the pane shows
        // the chosen option's preview.
        element("question-text-0").hover()
        pressOneUntilPicked()
        assertPicked(pane: pane)

        // The note hides behind Add note; ↩ in it submits.
        XCTAssertFalse(element("question-notes-0").exists, "the note shows before Add note")
        element("question-add-note").click()
        let notes = element("question-notes-0")
        XCTAssertTrue(notes.waitForExistence(timeout: 5), "Add note opened no note")
        notes.click()
        notes.typeText(Self.notes)
        notes.typeKey(.return, modifierFlags: [])

        await waitForAnswerFile("↩ in the note")
        let sent = try JSONSerialization.jsonObject(with: Data(contentsOf: questionAnswerFile)) as? [String: Any]
        let updated = ((sent?["response"] as? [String: Any])?["response"] as? [String: Any])?["updatedInput"] as? [String: Any]
        let question = "Which card layout do you prefer?"
        XCTAssertEqual((updated?["answers"] as? [String: String])?[question], "Stacked")
        let annotation = (updated?["annotations"] as? [String: Any])?[question] as? [String: String]
        XCTAssertEqual(annotation?["notes"], Self.notes)
        XCTAssertTrue(annotation?["preview"]?.contains("Body text and details") == true, "annotation: \(String(describing: annotation))")
        waitUntilGone("question-card")

        assertAnsweredRecord(toolUseID)

        // Rebuilt from Claude's transcript: the daemon restarts (forgetting the live conversation) and the app relaunches.
        app.terminate()
        daemon.kill()
        try await daemon.start()
        launchApp()
        selectRootAgent(timeout: 20)
        assertAnsweredRecord(toolUseID, timeout: 30)
    }

    /// Several questions are tabs (✓ once answered); Other turns into a field in place; answers in progress outlive the
    /// card's view (#594): another session shown and this one again, still question 2 with its typed answer, and
    /// question 1's pick.
    func testTabsOtherAndAPartialAnswerSurviveSwitchingSessions() async throws {
        try installQuestionFakeClaude(secondQuestion: true)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "work"])
        launchApp()
        selectRootAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        send("ask me")

        let stacked = element("question-option-0-0")
        XCTAssertTrue(stacked.waitForExistence(timeout: 20), "no question card")
        let first = element("question-tab-0"), second = element("question-tab-1")
        XCTAssertTrue(first.exists && second.exists, "no tabs")
        XCTAssertTrue(first.isSelected, "the first tab isn't current")
        stacked.click()
        waitForText(first, containing: "Answered")
        element("question-next").click()
        XCTAssertTrue(element("question-option-1-0").waitForExistence(timeout: 5), "Next didn't show question 2")
        XCTAssertTrue(second.isSelected, "the second tab isn't current")

        // Other: a row until picked, then a field in its place.
        XCTAssertFalse(element("question-other-1").exists, "Other is a field before it is picked")
        element("question-other-row-1").click()
        let other = element("question-other-1")
        XCTAssertTrue(other.waitForExistence(timeout: 5), "Other didn't turn into a field")
        other.click()
        other.typeText("Teal")
        XCTAssertTrue(element("question-submit").isEnabled, "a typed Other doesn't answer")
        // Multi-select: its mark unticks Other (the field goes, the text kept) and ticks it again.
        element("question-other-row-1").click()
        waitUntilGone("question-other-1")
        element("question-other-row-1").click()
        XCTAssertTrue(other.waitForExistence(timeout: 5), "Other didn't tick again")
        XCTAssertEqual(other.value as? String, "Teal", "unticking lost the typed answer")

        let work = element("session-row-work")
        XCTAssertTrue(work.waitForExistence(timeout: 10), "no row for work")
        work.click()
        waitUntilGone("question-card")
        selectRootAgent(timeout: 20)

        XCTAssertTrue(element("question-card").waitForExistence(timeout: 10), "the question card didn't come back")
        let kept = element("question-other-1")
        XCTAssertTrue(kept.waitForExistence(timeout: 5), "not on question 2")
        XCTAssertEqual(kept.value as? String, "Teal", "the typed answer was lost")
        element("question-tab-0").click()
        XCTAssertTrue(element("question-option-0-0").waitForExistence(timeout: 5), "the tab didn't show question 1")
        element("question-text-0").hover()
        assertPicked(pane: element("question-preview"))
    }

    /// Several calls in one turn (#1703) are one card: ten questions as tabs, the last call's joining while the person
    /// answers without moving them; one Submit sends each call its own answers (one with all of its own skipped: denied).
    func testSeveralCallsShareOneCardAndEachGetsItsOwnAnswers() async throws {
        try installSeveralQuestionCallsFakeClaude(counts: [4, 4, 2])
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        send("ask me")

        XCTAssertTrue(element("question-tab-7").waitForExistence(timeout: 20), "the second call's questions aren't on the card")
        XCTAssertEqual(transcript.descendants(matching: .any).matching(identifier: "question-card").count, 1, "more than one card")
        waitForProgress("Question 1 of 8")
        pick(0, question: 0)
        element("question-next").click()
        pick(0, question: 1)

        // The last call arrives: two more tabs, the person still on question 2 with their pick.
        try releaseLastQuestionCall()
        XCTAssertTrue(element("question-tab-9").waitForExistence(timeout: 20), "the last call's questions didn't join")
        waitForProgress("Question 2 of 10")
        waitForText(element("question-tab-1"), containing: "Answered")

        // Back to change the first answer, then on.
        element("question-tab-0").click()
        pick(1, question: 0)
        element("question-next").click()
        XCTAssertTrue(element("question-option-1-0").waitForExistence(timeout: 5), "Next didn't show question 2")
        element("question-next").click()
        for question in 2..<4 {
            pick(0, question: question)
            element("question-next").click()
        }
        attachWindow("question-card-middle")
        for question in 4..<8 {
            XCTAssertTrue(element("question-option-\(question)-0").waitForExistence(timeout: 5), "not on question \(question + 1)")
            element("question-skip").click()
        }
        pick(0, question: 8)
        element("question-next").click()
        waitForProgress("Question 10 of 10")
        XCTAssertFalse(element("question-submit").isEnabled, "Submit with a question open")
        pick(1, question: 9)
        XCTAssertTrue(element("question-tab-9").isHittable, "the current tab isn't in view")
        attachWindow("question-card-last")
        XCTAssertFalse(FileManager.default.fileExists(atPath: questionAnswersFile.path + ".part"), "answers left before Submit")
        element("question-submit").click()
        waitUntilGone("question-card")

        let arrived = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in FileManager.default.fileExists(atPath: self.questionAnswersFile.path) }, object: nil)
        let outcome = await XCTWaiter().fulfillment(of: [arrived], timeout: 20)
        XCTAssertEqual(outcome, .completed, "not every call was answered")
        var replies: [String: [String: Any]] = [:]
        for line in try String(contentsOf: questionAnswersFile, encoding: .utf8).split(separator: "\n") {
            let sent = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            let response = try XCTUnwrap(sent?["response"] as? [String: Any])
            replies[try XCTUnwrap(response["request_id"] as? String)] = response["response"] as? [String: Any]
        }
        func answers(_ request: String) -> [String: String]? {
            (replies[request]?["updatedInput"] as? [String: Any])?["answers"] as? [String: String]
        }
        XCTAssertEqual(replies.count, 3)
        XCTAssertEqual(answers("ask-1"), ["Question 1-1?": "Two", "Question 1-2?": "One", "Question 1-3?": "One", "Question 1-4?": "One"])
        XCTAssertEqual(replies["ask-2"]?["behavior"] as? String, "deny")
        XCTAssertEqual(answers("ask-3"), ["Question 3-1?": "One", "Question 3-2?": "Two"])
    }

    private func pick(_ option: Int, question: Int) {
        let row = element("question-option-\(question)-\(option)")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "not on question \(question + 1)")
        row.click()
    }

    /// The line over the question, drawn in capitals.
    private func waitForProgress(_ text: String) {
        let line = transcript.staticTexts.matching(NSPredicate(format: "label ==[c] %@ OR value ==[c] %@", text, text)).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 10), "the card doesn't read \"\(text)\"")
    }

    private func attachWindow(_ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Skip leaves the shown question only: the card stays on the next one and nothing is sent until none is left.
    func testSkipMovesToTheNextQuestionAndSendsAfterTheLast() async throws {
        let toolUseID = try installQuestionFakeClaude(secondQuestion: true)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        send("ask me")

        XCTAssertTrue(element("question-option-0-0").waitForExistence(timeout: 20), "no question card")
        element("question-skip").click()
        XCTAssertTrue(element("question-option-1-0").waitForExistence(timeout: 5), "Skip didn't show question 2")
        waitForText(element("question-tab-0"), containing: "Skipped")
        XCTAssertFalse(FileManager.default.fileExists(atPath: questionAnswerFile.path), "Skip answered for every question")
        element("question-skip").click()
        await waitForAnswerFile("Skip on the last question")
        XCTAssertTrue(inTranscript("question-record-\(toolUseID)").waitForExistence(timeout: 20), "no record after Skip")
        waitUntilGone("question-card")
    }

    /// A ~600-character question (#583) is never cut to "…": its text is as tall as the whole question laid out at its
    /// width, and the card stays inside the transcript's column. Skip answers and leaves a Skipped record.
    func testALongQuestionShowsInFullAndSkipLeavesASkippedRecord() async throws {
        let sentence = "The JSON project can express everything the YAML one does, and a full Debug build from a hand-edited "
            + "project with a synchronized Sources folder succeeds. "
        let question = String(repeating: sentence, count: 4) + "Adopt it?"
        XCTAssertGreaterThanOrEqual(question.count, 600)
        let toolUseID = try installQuestionFakeClaude(question: question)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        send("ask me")

        let text = element("question-text-0")
        XCTAssertTrue(text.waitForExistence(timeout: 20), "no question text")
        let frames = ["agent-surface", "question-card", "question-text-0", "question-skip", "question-submit", "composer-field"]
            .map { "\($0) \(element($0).exists ? "\(element($0).frame)" : "missing")" }.joined(separator: ", ")
            + ", window \(app.windows.firstMatch.frame)"
        XCTAssertLessThanOrEqual(element("question-card").frame.maxX, transcript.frame.maxX + 1, "card overflows: \(frames)")
        let needed = (question as NSString).boundingRect(
            with: NSSize(width: text.frame.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin],
            // The card's question font (`TranscriptType.prose`, 15 pt regular since #939).
            attributes: [.font: NSFont.systemFont(ofSize: 15)]
        ).height
        XCTAssertGreaterThanOrEqual(text.frame.height, needed * 0.9, "question is shorter than its text (\(needed)): \(frames)")
        let skip = element("question-skip")
        // The transcript may still be sliding to the new card (`ScrollFollow`).
        let reachable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: skip)
        XCTAssertEqual(XCTWaiter().wait(for: [reachable], timeout: 5), .completed, "Skip is out of reach: \(frames)")
        skip.click()
        await waitForAnswerFile("Skip")
        let record = inTranscript("question-record-\(toolUseID)")
        XCTAssertTrue(record.waitForExistence(timeout: 20), "no record after Skip")
        waitForText(record.staticTexts.firstMatch, containing: "Skipped")
        waitUntilGone("question-card")
    }

    /// Interrupted while it waits: the card goes and the call reads "Not answered · turn stopped".
    func testAnInterruptedQuestionIsNotAnswered() async throws {
        let toolUseID = try installQuestionFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        send("ask me")
        XCTAssertTrue(element("question-card").waitForExistence(timeout: 20), "no question card")
        let interrupt = element("composer-interrupt")
        XCTAssertTrue(interrupt.waitForExistence(timeout: 5), "no Interrupt")
        interrupt.click()
        let record = inTranscript("question-record-\(toolUseID)")
        XCTAssertTrue(record.waitForExistence(timeout: 20), "no record after the interrupt")
        waitForText(record.staticTexts.firstMatch, containing: "Not answered")
        waitUntilGone("question-card")
    }

    /// A message typed while the card waits declines it and goes as the next message (#930): no click on the card.
    func testATypedMessageDeclinesTheQuestionAndIsSent() async throws {
        let toolUseID = try installQuestionFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        send("ask me")
        XCTAssertTrue(element("question-card").waitForExistence(timeout: 20), "no question card")
        send("do the other thing")
        let record = inTranscript("question-record-\(toolUseID)")
        XCTAssertTrue(record.waitForExistence(timeout: 20), "no record after the typed message")
        waitUntilGone("question-card")
        let message = transcript.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "do the other thing", "do the other thing")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 20), "the typed message isn't in the transcript")
        let queued = transcript.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'message-action-send-now-'"))
        XCTAssertEqual(queued.count, 0, "the message stayed queued")
    }

    /// Scrolled away from a waiting card, the Latest pill reads "Needs your input"; a click lands on the card.
    func testScrolledAwayThePillSaysNeedsYourInputAndLandsOnTheCard() async throws {
        let sentence = "The JSON project can express everything the YAML one does, and a full Debug build from a hand-edited "
            + "project with a synchronized Sources folder succeeds. "
        try installQuestionFakeClaude(question: String(repeating: sentence, count: 16) + "Adopt it?")
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent(timeout: 20)
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        send("ask me")
        XCTAssertTrue(element("question-skip").waitForExistence(timeout: 20), "no question card")

        transcript.scroll(byDeltaX: 0, deltaY: 4000)
        let pill = element("jump-to-latest")
        XCTAssertTrue(pill.waitForExistence(timeout: 10), "no pill when scrolled away")
        waitForLabel(pill, containing: "Needs your input")
        pill.click()
        waitUntilGone("jump-to-latest")
        XCTAssertTrue(element("question-skip").isHittable, "the pill didn't land on the card")
    }
}
