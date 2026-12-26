import XCTest

/// The merge queue on the phone and iPad (#1593, ADR 0061), against a fixture whose session `feature` submitted a commit to
/// a queue that pushes to a bare folder on the Mac: the approval card, the row, the line and its log, the archive question,
/// the project page, and the landing. Its check waits until the test lets it through, so each state holds still.
final class MergeQueueUITests: PercolatorCompanionUITestCase {
    private var app: XCUIApplication!
    private var fixture: Fixture!

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private var row: XCUIElement { element("session-row-feature") }

    private func launch() async throws {
        fixture = try await startFixture(FixtureSpec(sessions: ["main", "feature"], fakeClaudeTurn: .text, queuedSession: "feature"))
        app = launchApp(pairedWith: fixture)
        XCTAssertTrue(row.waitForExistence(timeout: 30), app.debugDescription)
    }

    /// The list beside the detail (iPad) or one back from it (iPhone).
    private func showList() {
        if app.windows.firstMatch.frame.width < 600, !row.isHittable { app.navigationBars.buttons.element(boundBy: 0).tap() }
        XCTAssertTrue(row.waitForExistence(timeout: 10) && row.isHittable, app.debugDescription)
    }

    private func openSession() {
        showList()
        row.tap()
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 15), app.debugDescription)
    }

    private func openProject() {
        showList()
        element("project-header-demo").tap()
        XCTAssertTrue(element("project-page").waitForExistence(timeout: 15), app.debugDescription)
    }

    private func wait(_ element: XCUIElement, _ format: String, _ text: String, line: UInt = #line) {
        let holds = XCTNSPredicateExpectation(predicate: NSPredicate(format: format, text), object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [holds], timeout: 30), .completed, "never \(format) \(text): \(app.debugDescription)", line: line)
    }

    private func waitForLine(_ text: String, line: UInt = #line) { wait(element("merge-queue-line"), "label CONTAINS %@", text, line: line) }

    private func approve() {
        let allow = app.buttons["merge-queue-consent-allow"].firstMatch
        XCTAssertTrue(allow.waitForExistence(timeout: 15), app.debugDescription)
        // The buttons arm once the card has been up for a second.
        let armed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: allow)
        XCTAssertEqual(XCTWaiter().wait(for: [armed], timeout: 15), .completed, "Allow never armed")
        allow.tap()
        XCTAssertTrue(element("merge-queue-consent").waitForNonExistence(timeout: 15), "the card stayed after the answer")
    }

    private func tapArchive() {
        showList()
        row.press(forDuration: 1.2)
        let archive = app.buttons["session-menu-archive"]
        XCTAssertTrue(archive.waitForExistence(timeout: 5), app.debugDescription)
        archive.tap()
    }

    private func pick(_ id: String, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 15), app.debugDescription, line: line)
        button.tap()
        XCTAssertTrue(button.waitForNonExistence(timeout: 10), "the question stayed after its answer", line: line)
    }

    /// The queue on the Mac once `holds`.
    @discardableResult
    private func waitForQueue(_ what: String, _ holds: (QueueState) -> Bool) async throws -> QueueState {
        let deadline = ContinuousClock.now + .seconds(40)
        while ContinuousClock.now < deadline {
            let state = try await harness.mergeQueue(fixture)
            if holds(state) { return state }
            try await Task.sleep(for: .milliseconds(300))
        }
        throw Timeout(what: "\(what): \(try await harness.mergeQueue(fixture))")
    }

    private struct Timeout: Error { let what: String }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// The card names the target, its address and the command, and is replaced when the agent proposes another one; what is
    /// approved is what it shows. Then the check, its log, Archive When Landed with its way back, and the landing.
    func testApprovedWorkLandsAndItsSessionIsArchivedAfterIt() async throws {
        try await launch()
        wait(row, "label CONTAINS %@", "Asks you how to land")
        openSession()
        let command = element("merge-queue-consent-command")
        XCTAssertTrue(command.waitForExistence(timeout: 15), app.debugDescription)
        waitForLine("Choose above how this lands")
        XCTAssertTrue(element("merge-queue-consent-method-queue").isSelected, app.debugDescription)
        XCTAssertTrue(element("merge-queue-consent-target").label.hasSuffix("/origin.git"), app.debugDescription)
        let asked = try await harness.mergeQueue(fixture).asked
        let seeded = try XCTUnwrap(asked)
        try await harness.mergeQueue(fixture, propose: "scripts/other.sh")
        wait(command, "value CONTAINS %@", "scripts/other.sh")
        try await harness.mergeQueue(fixture, propose: seeded)
        wait(command, "value CONTAINS %@", "echo checked")
        attach("mq-consent")
        // Typed as a shell needs it: no dash for `--`, no curled quotes, no capital.
        let typed = " # --no-dash \"quoted\" it's"
        command.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.95)).tap() // after its last character
        command.typeText(typed)
        let shown = try XCTUnwrap(command.value as? String)
        XCTAssertTrue(shown.contains("--no-dash \"quoted\" it's"), shown)
        attach("mq-typing")
        approve()
        let approved = try await harness.mergeQueue(fixture).approved
        XCTAssertEqual(approved, shown, "approved another command than the card showed")

        waitForLine("Landing on main · Checking")
        attach("mq-verifying")
        element("merge-queue-line-log").tap()
        showChecks()
        attach("mq-log")
        pick("merge-queue-log-done")
        showList()
        wait(row, "label CONTAINS %@", "Landing on main · Checking")

        tapArchive()
        XCTAssertTrue(app.buttons["archive-queued-remove"].waitForExistence(timeout: 15), app.debugDescription)
        attach("mq-archive")
        pick("archive-queued-cancel")
        tapArchive()
        pick("archive-queued-when-landed")
        try await waitForQueue("Archive When Landed") { $0.archivesSession }
        // Taken back above the composer, then chosen again.
        openSession()
        waitForLine("Archives when landed")
        element("merge-queue-line-menu").tap()
        let keep = app.buttons["Don't Archive When Landed"].firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 5), app.debugDescription)
        attach("mq-line-menu")
        keep.tap()
        try await waitForQueue("no Archive When Landed") { !$0.archivesSession }
        tapArchive()
        pick("archive-queued-when-landed")

        try await harness.mergeQueue(fixture, finish: true)
        let landed = try await waitForQueue("the landing") { $0.finished != nil }
        XCTAssertEqual(landed.finished, "landed")
        XCTAssertTrue(landed.isOnRemote)
        XCTAssertTrue(row.waitForNonExistence(timeout: 20), "the landed session wasn't archived")
        element("project-header-demo").tap()
        let commit = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'merge-queue-landed-'")).firstMatch
        XCTAssertTrue(commit.waitForExistence(timeout: 10), app.debugDescription)
        attach("mq-landed")
    }

    /// The checks' output: beside the steps (iPad) or behind their row (iPhone).
    private func showChecks(line: UInt = #line) {
        let checks = element("landing-step-checks")
        XCTAssertTrue(checks.waitForExistence(timeout: 10), app.debugDescription, line: line)
        attach("mq-details")
        if !element("slot-job-output").exists { checks.tap() }
        XCTAssertTrue(element("slot-job-output").waitForExistence(timeout: 10), "the log is empty: \(app.debugDescription)", line: line)
    }

    /// #1607: landed work leaves a card in the conversation, whose Details list the steps and their output.
    func testLandedWorkLeavesACardWithItsDetails() async throws {
        try await launch()
        openSession()
        approve()
        try await harness.mergeQueue(fixture, finish: true)
        try await waitForQueue("the landing") { $0.finished == "landed" }
        XCTAssertTrue(element("landing-card-landed").waitForExistence(timeout: 20), app.debugDescription)
        attach("mq-landed-card")
        // A drawn row's button isn't `isHittable` to XCUITest.
        app.buttons["landing-details"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        showChecks()
        attach("mq-landed-output")
        pick("merge-queue-log-done")
        // #1632: the card archives the session, asking nothing.
        let archive = app.buttons["landing-archive"].firstMatch
        XCTAssertTrue(archive.waitForExistence(timeout: 5), "the card has no Archive Session")
        archive.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(element("landing-card-landed").waitForNonExistence(timeout: 20), "the card's Archive Session archived nothing")
    }

    /// The project page pauses, resumes and opens the session; removing the project names the queued work; Remove from Queue
    /// and Archive takes it out and nothing is pushed.
    func testPauseResumeAndRemoveFromQueue() async throws {
        try await launch()
        openSession()
        approve()
        waitForLine("Landing on main · Checking")
        openProject()
        pick("merge-queue-pause")
        let resume = app.buttons["merge-queue-resume"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 10), app.debugDescription)
        try await waitForQueue("the pause") { $0.pause == "person" && $0.queued == "waiting" }
        // The row's other parts do nothing: only its button resumes.
        element("merge-queue-paused").tap()
        XCTAssertFalse(resume.waitForNonExistence(timeout: 2), "a tap beside Resume resumed")
        attach("mq-paused")
        resume.tap()
        try await waitForQueue("the check to run again") { $0.pause == nil && $0.queued == "verifying" }
        element("merge-queue-entry-menu-feature").tap()
        let open = app.buttons["Open Session"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5), app.debugDescription)
        attach("mq-entry-menu")
        open.tap()
        waitForLine("Landing on main · Checking")

        showList()
        element("project-header-demo").press(forDuration: 1.2)
        let remove = app.buttons["project-menu-remove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5), app.debugDescription)
        remove.tap()
        XCTAssertTrue(app.buttons["remove-project-confirm"].waitForExistence(timeout: 10), app.debugDescription)
        let named = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "1 submission is in the merge queue and won't land.")).firstMatch
        XCTAssertTrue(named.exists, app.debugDescription)
        // Its Cancel is the system's (a dialog draws none): a tap outside.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.45)).tap()
        XCTAssertTrue(app.buttons["remove-project-confirm"].waitForNonExistence(timeout: 5))

        tapArchive()
        pick("archive-queued-remove")
        let left = try await waitForQueue("the removal") { $0.queued == nil || self.app.buttons["archive-refusal-confirm"].exists }
        XCTAssertFalse(left.isOnRemote, "removed work was pushed")
    }
}

/// The host's sample sidebar (`DemoSidebarSeed`): every state of the queue, in light, dark and the largest text, kept as
/// pictures, with what VoiceOver reads.
final class MergeQueueSampleUITests: PercolatorCompanionUITestCase {
    private var app: XCUIApplication!

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    func testEachStateInLight() async throws { try await showEachState("light") }
    func testEachStateInDark() async throws { try await showEachState("dark") }
    func testEachStateInTheLargestText() async throws {
        try await showEachState("light", textSize: "UICTContentSizeCategoryAccessibilityXXXL", name: "largest")
    }

    override func tearDown() async throws {
        if let harness, let udid = ProcessInfo.processInfo.environment["SIMULATOR_UDID"] { try? await harness.look(udid: udid, appearance: "light", clearsStatusBar: true) }
        try await super.tearDown()
    }

    private func showEachState(_ appearance: String, textSize: String? = nil, name: String? = nil) async throws {
        let name = name ?? appearance
        let udid = try XCTUnwrap(ProcessInfo.processInfo.environment["SIMULATOR_UDID"], "not in a simulator")
        try await harness.look(udid: udid, appearance: appearance)
        let fixture = try await startFixture(FixtureSpec(demoSidebar: true))
        app = launchApp(pairedWith: fixture, textSize: textSize)
        XCTAssertTrue(element("sessions.list").waitForExistence(timeout: 30), app.debugDescription)

        let verifying = reveal("session-row-verifying in the merge queue")
        XCTAssertTrue(verifying.label.contains("Landing on main · Checking"), verifying.label)
        let second = element("session-row-second in the merge queue")
        XCTAssertTrue(second.label.contains("Will land on main · 2nd in line"), second.label)
        attach("mq-list-\(name)")
        reveal("project-header-queue").tap()
        XCTAssertTrue(element("project-page").waitForExistence(timeout: 10), app.debugDescription)
        scrollPage(to: "merge-queue-entry-menu-second in the merge queue")
        attach("mq-page-\(name)")
        back()
        reveal("session-row-third, archives when landed").tap()
        XCTAssertTrue(element("merge-queue-line").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element("merge-queue-line").label.contains("Archives when landed"))
        attach("mq-line-\(name)")
        back()
        reveal("project-header-queue-paused").tap()
        XCTAssertTrue(element("project-page").waitForExistence(timeout: 10), app.debugDescription)
        scrollPage(to: "merge-queue-entry-menu-waiting in a paused queue")
        XCTAssertTrue(element("merge-queue-resume").exists, app.debugDescription)
        attach("mq-page-paused-\(name)")
        back()
        let asks = reveal("session-row-asks to land for the first time")
        XCTAssertTrue(asks.label.contains("Asks you how to land"), asks.label)
        asks.tap()
        let allow = element("merge-queue-consent-allow")
        XCTAssertTrue(allow.waitForExistence(timeout: 10), app.debugDescription)
        let window = app.windows.firstMatch.frame
        for id in ["merge-queue-consent-allow", "merge-queue-consent-without-checks", "merge-queue-consent-not-now"] {
            let button = element(id).frame
            XCTAssertTrue(button.minX >= window.minX && button.maxX <= window.maxX, "\(id) runs off the screen: \(button)")
        }
        attach("mq-card-\(name)")
        back()
        for (session, picture) in [
            ("asks to land with another command", "card-changed"), ("verifying in the merge queue", "line-verifying"),
            ("second in the merge queue", "line-second"), ("came back from the queue", "line-returned"),
            ("rebasing in the merge queue", "line-rebasing"), ("pushing from the merge queue", "line-pushing"),
            ("waiting while you paused it", "line-held"), ("waiting for the remote", "line-remote"),
        ] {
            reveal("session-row-\(session)").tap()
            XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10), app.debugDescription)
            try await Task.sleep(for: .milliseconds(700))
            attach("mq-\(picture)-\(name)")
            if picture == "line-verifying" {
                let menu = element("merge-queue-line-menu")
                XCTAssertTrue(menu.frame.width >= 44 && menu.frame.height >= 44, "too small to tap: \(menu.frame)")
                menu.tap()
                let remove = app.buttons["Remove from Queue"].firstMatch
                XCTAssertTrue(remove.waitForExistence(timeout: 5), app.debugDescription)
                attach("mq-menu-\(name)")
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
                XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
            }
            if picture == "line-remote" {
                element("merge-queue-line-show-queue").tap()
                XCTAssertTrue(element("project-page").waitForExistence(timeout: 10), "Show Queue shows no page: \(app.debugDescription)")
            }
            back()
        }
        for project in ["queue-held", "queue-remote"] {
            reveal("project-header-\(project)").tap()
            XCTAssertTrue(element("project-page").waitForExistence(timeout: 10), app.debugDescription)
            scrollPage(to: "merge-queue-resume")
            attach("mq-page-\(project)-\(name)")
            back()
        }
    }

    /// Scrolled to where a finger reaches it, clear of the bars.
    private func reveal(_ id: String) -> XCUIElement {
        let target = element(id)
        let list = element("sessions.list")
        // Rows off the screen don't exist: down first, then up for one that lies above.
        for attempt in 0..<60 {
            if target.exists, target.frame.minY > 160, target.frame.maxY < list.frame.maxY - 190 { return target }
            let up = target.exists ? target.frame.minY <= 160 : attempt >= 20
            let from = list.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: up ? 0.4 : 0.7))
            let to = list.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: up ? 0.6 : 0.4))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0.1)
        }
        XCTFail("\(id) never came into view: \(app.debugDescription)")
        return target
    }

    /// Only as far as needed: large text puts the queue below the screen.
    private func scrollPage(to id: String) {
        let page = element("project-page")
        for _ in 0..<8 where !element(id).isHittable { page.swipeUp(velocity: .slow) }
        XCTAssertTrue(element(id).isHittable, "\(id) never came into view: \(app.debugDescription)")
    }

    private func back() {
        let list = element("sessions.list")
        // An iPad keeps the list beside the detail; its first bar button is another one.
        if app.windows.firstMatch.frame.width < 600 { app.navigationBars.buttons.element(boundBy: 0).tap() }
        XCTAssertTrue(list.waitForExistence(timeout: 10))
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
