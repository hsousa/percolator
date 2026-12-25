import XCTest

final class SidebarUITests: PercolatorUITestCase {
    func testSidebarListsProjectsAndSessionsAndSelectingOneShowsIt() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()

        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))
        XCTAssertTrue(element("session-row-feature").exists)
        // The root session is a row of its own under the header (#892).
        XCTAssertTrue(rootRow().exists, "the root session has no row")

        element("session-row-feature").click()
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        waitForWindowTitle("feature")

        selectRoot()
        waitForRootTitle()
    }

    /// The header's `+` opens New Session in the palette on that project (#866); the prompt names the session (#209).
    func testCreatingASessionFromTheProjectHeaderAddsAndSelectsIt() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()

        openNewSession { self.newSessionButton().click() }
        let project = element("palette-new-session-project")
        XCTAssertTrue(project.waitForExistence(timeout: 5))
        XCTAssertEqual(project.label, "demo", "New Session isn't on the header's project")
        createSession(prompt: "scratch")

        XCTAssertTrue(element("session-row-scratch").waitForExistence(timeout: 20))
        waitForWindowTitle("scratch")
    }

    /// The sidebar has no filter field (#304): every live session is listed.
    func testTheSidebarHasNoFilter() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "feature", "other"])
        launchApp()

        XCTAssertTrue(element("session-row-feature").waitForExistence(timeout: 20))
        XCTAssertTrue(element("session-row-other").exists)
        XCTAssertFalse(app.searchFields.firstMatch.exists, "the sidebar still has a filter field")
    }

    /// The sidebar lists live sessions only (#216): an archived one is in the project page's history instead.
    func testAnArchivedSessionIsListedInTheProjectHistoryNotTheSidebar() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature", "other"])
        try await daemon.archive(seed.sessions[1])
        launchApp()

        XCTAssertTrue(element("session-row-other").waitForExistence(timeout: 20))
        XCTAssertFalse(element("session-row-feature").exists, "an archived session is listed in the sidebar")

        openProjectPage()
        XCTAssertTrue(element("project-history-row-\(seed.sessions[1].id.description)").waitForExistence(timeout: 10))
        XCTAssertFalse(element("project-history-row-\(seed.sessions[2].id.description)").exists, "a live session is in the history")
        XCTAssertFalse(element("session-row-feature").exists)
    }

    /// The header is always tile and name (#892): its label is the project's name alone. A session named after the
    /// project is its own row, which gains the state once a prompt runs there ("Working": the fake turn never ends).
    func testTheHeaderStaysMinimalAndTheRootRowShowsItsState() async throws {
        try installWorkingFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()

        let header = projectHeader()
        XCTAssertTrue(header.waitForExistence(timeout: 20))
        XCTAssertEqual(header.label, "demo", "the header isn't minimal")

        selectRootAgent()
        sendPrompt("hello")
        let row = rootRow()
        let working = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH 'demo, Working'"), object: row)
        XCTAssertEqual(XCTWaiter().wait(for: [working], timeout: 20), .completed, "the root row's label is \"\(row.label)\"")
        XCTAssertEqual(header.label, "demo", "the header took the row's state")
    }

    /// The host row above the list and the sidebar footer: the providers card and the build queue card (shown once the daemon reports
    /// pools: idle before a job is queued, if at all, then counting it).
    func testTheFooterShowsHostProvidersAndQueue() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "feature"])
        launchApp()

        XCTAssertTrue(element("sidebar-footer").waitForExistence(timeout: 20))
        let host = element("host-button")
        XCTAssertTrue(host.waitForExistence(timeout: 10))
        XCTAssertEqual(host.value as? String, "This Mac")
        XCTAssertTrue(element("footer-providers").waitForExistence(timeout: 20))
        let accounts = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'footer-account-'"))
        XCTAssertTrue(accounts.firstMatch.waitForExistence(timeout: 10), "no account row in the providers card")
        // No job queued: no card, or (a daemon that reports pools from the start, as in the VM lane: #1510) an idle one.
        let queue = element("footer-queue")
        if queue.exists {
            XCTAssertTrue(queue.label.contains("Idle"), "the queue card shows a queue before one: \"\(queue.label)\"")
        }

        guard case let .worktree(path, _, _, _) = seed.sessions[1].workspace else { return XCTFail("not a worktree") }
        _ = try daemon.enqueueSlot(worktree: path, label: "build", admitted: true)
        XCTAssertTrue(queue.waitForExistence(timeout: 20))
        let running = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS '1 running'"), object: queue)
        XCTAssertEqual(XCTWaiter().wait(for: [running], timeout: 20), .completed, "the queue card is \"\(queue.label)\"")
        openBuildQueue()
        XCTAssertTrue(element("slots-pool-xcode").waitForExistence(timeout: 5))
    }

    /// The queue opens in a popover (#1378): the footer keeps its height and the session list its room. (The harness
    /// has no small-window launch option, so this runs at the default window size with enough sessions to matter.)
    func testTheFooterNeverCoversTheList() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "a", "b", "c", "d"])
        launchApp()

        XCTAssertTrue(element("session-row-d").waitForExistence(timeout: 20))
        guard case let .worktree(path, _, _, _) = seed.sessions[1].workspace else { return XCTFail("not a worktree") }
        for index in 0..<3 {
            _ = try daemon.enqueueSlot(worktree: path, label: "job \(index)", admitted: index == 0)
        }
        let queue = element("footer-queue")
        XCTAssertTrue(queue.waitForExistence(timeout: 20))
        element("session-row-d").click()
        let footer = element("sidebar-footer")
        let before = footer.frame
        openBuildQueue()
        XCTAssertEqual(footer.frame.height, before.height, accuracy: 0.5, "opening the queue resized the footer")
        // The card's second click closes it (the popover closes on the press: the click must not reopen it).
        queue.click()
        waitUntilGone("build-queue-popover", timeout: 5)
        let selected = element("session-row-d")
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: selected)
        XCTAssertEqual(XCTWaiter().wait(for: [visible], timeout: 5), .completed, "the selected row is covered by the footer")

        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'session-row-'"))
        let hittable = rows.allElementsBoundByIndex.filter { $0.isHittable }
        XCTAssertGreaterThanOrEqual(hittable.count, 3, "the footer covers the session list")
    }
}
