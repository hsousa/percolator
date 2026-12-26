import PercolatorClient
import PercolatorProtocol
import XCTest

/// The merge queue (#1592, ADR 0061) on a throwaway repository whose `origin` is a bare folder in the test's home: an
/// agent's `.tool` connection submits, the person approves in the session, the row, line, log, project page and archive
/// question follow, and the work lands. The verify command waits for a file, so each state holds still.
final class MergeQueueUITests: PercolatorUITestCase {
    private var gate: URL { daemon.home.appending(path: "go") }
    private var verify: String { "echo checking; while [ ! -e \(gate.path) ]; do sleep 0.2; done; echo checked" }

    private struct Scene {
        let seed: TestDaemon.Seed
        let session: Session
        let worktree: URL
        let remote: URL
        let tool: ToolConnectionHelper
        var project: ProjectID { seed.project.id }
    }

    /// A worktree session `feature` with one commit, its agent's tool connection, shown in the window.
    private func scene() async throws -> Scene {
        try installRecordedFakeClaude()
        // The queue runs its command with the terminals' shell, and the scripted one ignores it.
        try daemon.scriptTerminalShell("exec /bin/zsh -f \"$@\"")
        let remote = daemon.home.appending(path: "origin.git", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        try daemon.git(["init", "--bare", "-b", "main"], in: remote)
        let seed = try await daemon.seed(sessions: ["main", "feature"], remotes: ["origin": remote.path])
        try daemon.git(["push", "origin", "main"], in: seed.repo)
        let session = seed.sessions[1]
        guard case .worktree(let path, _, _, _) = session.workspace else { throw HarnessError.noRootSession("feature") }
        let worktree = URL(fileURLWithPath: path, isDirectory: true)
        // The queue rebases and commits as the repository's own person.
        try daemon.git(["config", "user.name", "Test"], in: seed.repo)
        try daemon.git(["config", "user.email", "test@example.com"], in: seed.repo)
        try daemon.git(["config", "commit.gpgsign", "false"], in: seed.repo)
        try "work\n".write(to: worktree.appending(path: "work.txt"), atomically: true, encoding: .utf8)
        try daemon.git(["add", "work.txt"], in: worktree)
        try daemon.git(["commit", "-m", "work"], in: worktree)

        launchApp()
        let row = element("session-row-feature")
        XCTAssertTrue(row.waitForExistence(timeout: 20), "no row for the session")
        row.click()
        waitForWindowTitle("feature")
        let (client, _) = try await daemon.connect()
        addTeardownBlock { await client.close() }
        try await client.prompt("hello", to: session.agents[0].id)
        let tool = try await ToolConnectionHelper.connect(home: daemon.home)
        addTeardownBlock { await tool.close() }
        return Scene(seed: seed, session: session, worktree: worktree, remote: remote, tool: tool)
    }

    private func submit(_ scene: Scene) async throws {
        let params = MergeQueueSubmitParams(sessionID: scene.session.id, verify: verify, summary: "Added the work")
        guard case .mergeQueueTicket = try await scene.tool.send(.mergeQueueSubmit(params)) else { return XCTFail("the submission was refused") }
    }

    private func queue(_ scene: Scene) async throws -> ProjectMergeQueue? {
        try await daemon.withConnection { _, welcome in welcome.snapshot.mergeQueues.first { $0.projectID == scene.project } }
    }

    private func waitForQueue(_ what: String, _ scene: Scene, _ holds: @escaping (ProjectMergeQueue) -> Bool) async throws {
        _ = try await daemon.poll(what, timeout: .seconds(40)) { try await self.queue(scene).flatMap { holds($0) ? true : nil } }
    }

    private func approve() {
        let allow = app.buttons["merge-queue-consent-allow"].firstMatch
        XCTAssertTrue(allow.waitForExistence(timeout: 15), "the approval card never appeared")
        let armed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: allow)
        XCTAssertEqual(XCTWaiter().wait(for: [armed], timeout: 15), .completed, "Allow never armed")
        allow.click()
        XCTAssertTrue(element("merge-queue-consent").waitForNonExistence(timeout: 15), "the card stayed after the answer")
    }

    private func waitForLine(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let shown = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", text, text), object: element("merge-queue-line"))
        XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 30), .completed, "the line never said \(text)", file: file, line: line)
    }

    private func waitForRow(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: element("session-row-feature"))
        XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 30), .completed, "the row never said \(text)", file: file, line: line)
    }

    private func archiveFeature() {
        element("session-row-feature").rightClick()
        let item = app.menuItems["Archive"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the row's menu has no Archive")
        item.click()
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Approve, follow the check, ask to archive while it is queued, choose Archive When Landed: it lands on the remote and
    /// the session is archived.
    func testApprovedWorkLandsAndItsSessionIsArchivedAfterIt() async throws {
        let scene = try await scene()
        try await submit(scene)
        XCTAssertTrue(element("merge-queue-consent").waitForExistence(timeout: 15), "the first submission asked nothing")
        XCTAssertTrue(element("merge-queue-consent-target").exists, "the card doesn't show where it pushes")
        waitForRow("Asks you how to land")
        // The queue's rows go with the queue.
        element("merge-queue-consent-method-pullRequest").click()
        waitUntilGone("merge-queue-consent-target")
        element("merge-queue-consent-method-queue").click()
        XCTAssertTrue(element("merge-queue-consent-target").waitForExistence(timeout: 5), "the queue's rows never came back")
        attach("mq-consent")
        approve()

        waitForLine("Landing on main · Checking")
        waitForRow("Landing on main · Checking")
        attach("mq-verifying")
        element("merge-queue-line-log").click()
        XCTAssertTrue(element("merge-queue-log").waitForExistence(timeout: 10), "Details opened nothing")
        XCTAssertTrue(element("landing-step-checks").isSelected, "the running step isn't the one shown")
        XCTAssertTrue(element("landing-step-push").exists, "the step to come isn't listed")
        attach("mq-details")
        XCTAssertTrue(element("slot-job-output").waitForExistence(timeout: 10), "the log is empty")
        element("merge-queue-log-done").click()
        waitUntilGone("merge-queue-log")

        archiveFeature()
        let cancel = app.buttons["archive-queued-cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 15), "archiving a queued session asked nothing")
        XCTAssertTrue(app.buttons["archive-queued-remove"].firstMatch.exists)
        attach("mq-archive")
        cancel.click()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 10))
        archiveFeature()
        let whenLanded = app.buttons["archive-queued-when-landed"].firstMatch
        XCTAssertTrue(whenLanded.waitForExistence(timeout: 15))
        whenLanded.click()
        waitForLine("Archives when landed")
        // Taken back above the composer, then chosen again.
        element("merge-queue-line-menu").click()
        let keep = app.menuItems["Don't Archive When Landed"].firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 5), "the line's menu can't take Archive When Landed back")
        keep.click()
        let plain = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "NOT (value CONTAINS 'Archives when landed')"), object: element("merge-queue-line"))
        XCTAssertEqual(XCTWaiter().wait(for: [plain], timeout: 15), .completed, "the line still says it archives")
        archiveFeature()
        XCTAssertTrue(whenLanded.waitForExistence(timeout: 15))
        whenLanded.click()
        waitForLine("Archives when landed")

        try Data().write(to: gate)
        try await waitForQueue("the landing", scene) { $0.entries.isEmpty && $0.recent.first?.state == .landed }
        try daemon.git(["cat-file", "-e", "main:work.txt"], in: scene.remote)
        XCTAssertTrue(element("session-row-feature").waitForNonExistence(timeout: 20), "the landed session wasn't archived")
        openProjectPage()
        XCTAssertTrue(
            app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'merge-queue-landed-'")).firstMatch
                .waitForExistence(timeout: 10), "the project page lists nothing landed")
        attach("mq-landed")
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'merge-queue-landed-menu-'")).firstMatch.click()
        let log = app.menuItems["Details"].firstMatch
        XCTAssertTrue(log.waitForExistence(timeout: 5), "landed work has no log")
        log.click()
        XCTAssertTrue(element("slot-job-output").waitForExistence(timeout: 10), "the log of landed work is empty")
        element("merge-queue-log-done").click()
        waitUntilGone("merge-queue-log")

        // Its settings: the commands, what was approved, and Turn Off, after which the next submission asks again.
        openProjectSettings()
        let turnOff = element("settings-merge-queue-turn-off")
        for _ in 0..<12 where !turnOff.isHittable { element("settings-surface").scroll(byDeltaX: 0, deltaY: -200) }
        XCTAssertTrue(element("settings-merge-queue-verify").exists && element("settings-merge-queue-landed").exists)
        XCTAssertTrue(element("settings-landing-method").exists && element("settings-landing-when").exists)
        attach("mq-settings")
        turnOff.click()
        waitUntilGone("settings-merge-queue-turn-off")
        try await waitForQueue("the approval to be gone", scene) { $0.consent == nil }
    }

    /// #1607: landed work leaves a card in the conversation, whose Details list the steps and their output.
    func testLandedWorkLeavesACardWithItsDetails() async throws {
        let scene = try await scene()
        try Data().write(to: gate)
        try await submit(scene)
        approve()
        try await waitForQueue("the landing", scene) { $0.recent.first?.state == .landed }
        let card = element("landing-card-landed")
        XCTAssertTrue(card.waitForExistence(timeout: 20), "the conversation shows no card")
        attach("mq-landed-card")
        element("landing-details").click()
        XCTAssertTrue(element("merge-queue-log").waitForExistence(timeout: 10), "Details opened nothing")
        XCTAssertTrue(element("slot-job-output").waitForExistence(timeout: 10), "the checks' output is gone")
        element("landing-step-rebase").click()
        XCTAssertTrue(element("merge-queue-log-empty").waitForExistence(timeout: 5), "the rebase shows another step's output")
        element("merge-queue-log-commits").click()
        XCTAssertTrue(app.staticTexts["work"].firstMatch.waitForExistence(timeout: 5), "the commit isn't listed")
        attach("mq-landed-details")
        // Closes the commits and the sheet.
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("merge-queue-log")
        // #1632: the card archives the session, asking nothing.
        element("landing-archive").click()
        XCTAssertTrue(element("session-row-feature").waitForNonExistence(timeout: 20), "the card's Archive Session archived nothing")
    }

    /// The project page pauses and resumes; Remove from Queue and Archive takes the work out: nothing is pushed.
    func testPauseResumeAndRemoveFromQueue() async throws {
        let scene = try await scene()
        try await submit(scene)
        approve()
        waitForLine("Landing on main · Checking")
        openProjectPage()
        let pause = element("merge-queue-pause")
        XCTAssertTrue(pause.waitForExistence(timeout: 10), "the project page has no Merge Queue")
        pause.click()
        let resume = element("merge-queue-resume")
        XCTAssertTrue(resume.waitForExistence(timeout: 10), "the pause shows no Resume")
        try await waitForQueue("the paused queue", scene) { $0.pause?.reason == .person && $0.entries.first?.state == .waiting }
        attach("mq-paused")
        resume.click()
        waitUntilGone("merge-queue-resume")
        try await waitForQueue("the check to run again", scene) { $0.entries.first?.state == .verifying }

        archiveFeature()
        let remove = app.buttons["archive-queued-remove"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 15), "archiving a queued session asked nothing")
        remove.click()
        // Its unmerged branch, or a turn still ending, may ask next: that question is the archive's own.
        try await waitForQueue("the removal or the next question", scene) { queue in
            queue.entries.isEmpty || self.app.sheets.firstMatch.exists || self.app.dialogs.firstMatch.exists
        }
        XCTAssertThrowsError(try daemon.git(["cat-file", "-e", "main:work.txt"], in: scene.remote), "removed work was pushed")
    }
}

/// The sample sidebar's merge queues (`DemoSidebarSeed`), drawn in both appearances and kept as pictures.
final class MergeQueueDemoUITests: PercolatorUITestCase {
    override func makeDaemon() throws -> TestDaemon { try TestDaemon(demoSidebar: true) }

    // The flag takes a value: without one AppKit pairs it with the next argument and opens that as a file, with no window.
    func testTheSampleShowsEachStateInLight() async throws { try await showEachState("light") }
    func testTheSampleShowsEachStateInDark() async throws { try await showEachState("dark", arguments: ["-PercolatorDarkAppearance", "YES"]) }

    private func showEachState(_ name: String, arguments: [String] = []) async throws {
        launchApp(extraArguments: arguments)
        let verifying = element("session-row-verifying in the merge queue")
        XCTAssertTrue(verifying.waitForExistence(timeout: 20), "no queue in the sample")
        // Below the long first project: brought into view before the picture.
        for _ in 0..<12 where !verifying.isHittable { element("sidebar-column").scroll(byDeltaX: 0, deltaY: -120) }
        element("sidebar-column").scroll(byDeltaX: 0, deltaY: -160)
        XCTAssertTrue(verifying.label.contains("Landing on main · Checking"), verifying.label)
        XCTAssertTrue(element("session-row-second in the merge queue").label.contains("Will land on main · 2nd in line"))
        XCTAssertTrue(element("session-row-asks to land for the first time").label.contains("Asks you how to land"))
        attach("mq-sidebar-\(name)")
        projectHeader("queue").click()
        XCTAssertTrue(element("merge-queue-pause").waitForExistence(timeout: 10), "the page shows no queue")
        attach("mq-page-\(name)")
        projectHeader("queue-paused").click()
        XCTAssertTrue(element("merge-queue-resume").waitForExistence(timeout: 10), "the page shows no pause")
        attach("mq-page-paused-\(name)")
        element("session-row-asks to land for the first time").click()
        XCTAssertTrue(element("merge-queue-consent").waitForExistence(timeout: 10), "the session doesn't ask")
        attach("mq-card-\(name)")
        for (session, picture) in [
            ("queue-changed-0", "card-changed"), ("queue-0", "line-verifying"), ("queue-1", "line-second"), ("queue-2", "line-archives"),
            ("queue-3", "line-working"), ("queue-5", "line-returned"), ("queue-rebasing-0", "line-rebasing"),
            ("queue-pushing-0", "line-pushing"), ("queue-held-0", "line-held"), ("queue-remote-0", "line-remote"),
        ] {
            try await open(session)
            attach("mq-\(picture)-\(name)")
        }
        // The queue that stands still: the line leads to its page.
        element("merge-queue-line-show-queue").click()
        XCTAssertTrue(element("merge-queue-resume").waitForExistence(timeout: 10), "Show Queue shows no queue")
        attach("mq-page-remote-\(name)")
        try await open("queue-0")
        let menu = element("merge-queue-line-menu")
        XCTAssertTrue(menu.frame.width >= 24 && menu.frame.height >= 24, "a slim menu button: \(menu.frame)")
        menu.click()
        XCTAssertTrue(app.menuItems["Remove from Queue"].firstMatch.waitForExistence(timeout: 5))
        attach("mq-menu-\(name)")
        app.typeKey(.escape, modifierFlags: [])
    }

    /// Shows a sample session through its link: scrolling a long sidebar to each takes minutes.
    private func open(_ session: String) async throws {
        let host = try await daemon.withConnection { _, welcome in welcome.snapshot.sessions.first?.id.host }
        let id = SessionID(host: try XCTUnwrap(host), local: "demo-\(session)")
        let name = try await daemon.withConnection { _, welcome in welcome.snapshot.sessions.first { $0.id == id }?.name }
        try await openLink(AppURLRoute.sessionURL(id, scheme: PairingLink.debugScheme))
        waitForWindowTitle(try XCTUnwrap(name), timeout: 10)
        XCTAssertTrue(element("composer-field").waitForExistence(timeout: 10), "\(session) shows no composer")
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
