import XCTest

/// What the harness's open came to, readable while it may still run.
private final class EarlyOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?
    var value: String? { lock.withLock { stored } }
    func set(_ value: String) { lock.withLock { stored = value } }
}

/// Site prompts on the phone (#559): the fixture's root agent opens a public site the project has no decision on (the
/// harness's `browser-open`, as the agent's tool connection; the daemon gates it before any browser host work), and the
/// sheet over the session it asks in answers it. Same words and ids as the Mac's `BrowserApprovalUITests`.
final class BrowserApprovalUITests: PercolatorCompanionUITestCase {
    private static let url = "https://approval.test/start"

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// The root session on screen, its agent running (its MCP token lives while it does).
    private func showSession() async throws -> (XCUIApplication, Fixture) {
        let fixture = try await startFixture(FixtureSpec(project: "demo", fakeClaudeTurn: .text, browserAsks: true))
        let app = launchApp(pairedWith: fixture)
        let row = element(app, "session-row-demo")
        XCTAssertTrue(row.waitForExistence(timeout: 30), app.debugDescription)
        row.tap()
        XCTAssertTrue(element(app, "agent-surface").waitForExistence(timeout: 10), app.debugDescription)
        return (app, fixture)
    }

    /// The agent's open, under way (it returns once the prompt is answered).
    private func startOpen(_ fixture: Fixture) -> (Task<BrowserOutcome, any Error>, EarlyOutcome) {
        let harness = harness!
        let session = fixture.sessions[0].id
        // Read here: the class's statics are main-actor state, and the XCUI waits block the main actor (a read inside
        // the task waited for them, so the open only started once the sheet wait had timed out).
        let url = Self.url
        let early = EarlyOutcome()
        let open = Task.detached {
            do {
                let outcome = try await harness.browserOpen(fixture, session: session, url: url)
                early.set("\(outcome)")
                return outcome
            } catch {
                early.set("\(error)")
                throw error
            }
        }
        return (open, early)
    }

    /// No sheet: wait for the open's own answer (the daemon's 30 s prompt timeout, the harness's 30 s config wait), so
    /// the failure names why.
    private func waitForSheet(_ app: XCUIApplication, _ open: Task<BrowserOutcome, any Error>, _ early: EarlyOutcome) async {
        if !element(app, "browser-approval-sheet").waitForExistence(timeout: 30) {
            _ = try? await open.value
            XCTFail("no sheet; the open: \(early.value ?? "still waiting")\n\(app.debugDescription)")
        }
    }

    private func prompt() async throws -> (XCUIApplication, Task<BrowserOutcome, any Error>) {
        let (app, fixture) = try await showSession()
        let (open, early) = startOpen(fixture)
        await waitForSheet(app, open, early)
        return (app, open)
    }

    private func waitUntilEnabled(_ element: XCUIElement) {
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 10), .completed, "\(element) never armed")
    }

    private func waitUntilGone(_ element: XCUIElement) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed, "\(element) stayed")
    }

    func testDenyAnswersTheAgentsPromptAndTheOpenIsRefused() async throws {
        let (app, open) = try await prompt()
        // The agent's prompt: the session and site, the account-risk line of a first grant, all three answers.
        XCTAssertTrue(app.staticTexts["Allow demo to use approval.test?"].exists, app.debugDescription)
        XCTAssertTrue(element(app, "browser-approval-first-grant").exists)
        XCTAssertTrue(element(app, "browser-approval-allow").exists)
        XCTAssertFalse(element(app, "browser-approval-asker").exists)
        let deny = element(app, "browser-approval-deny")
        waitUntilEnabled(deny)
        deny.tap()
        waitUntilGone(element(app, "browser-approval-sheet"))
        let outcome = try await open.value
        XCTAssertEqual(outcome.outcome, "refused", "\(outcome)")
        XCTAssertEqual(outcome.code, "siteDenied", "\(outcome)")
    }

    func testAllowForThisSessionOpensTheSite() async throws {
        let (app, open) = try await prompt()
        let allowOnce = element(app, "browser-approval-allow-once")
        XCTAssertEqual(allowOnce.label, "Allow for this session")
        waitUntilEnabled(allowOnce)
        allowOnce.tap()
        waitUntilGone(element(app, "browser-approval-sheet"))
        let outcome = try await open.value
        XCTAssertEqual(outcome.outcome, "opened", "\(outcome)")
    }

    /// A prompt arriving while a child view presents (the tabs popover) waits for it to go, then shows.
    func testAPromptWaitsForAnotherPresentation() async throws {
        let (app, fixture) = try await showSession()
        element(app, "workspace.tabs").tap()
        XCTAssertTrue(element(app, "workspace.tabs.popover").waitForExistence(timeout: 5), app.debugDescription)
        let (open, early) = startOpen(fixture)
        let sheet = element(app, "browser-approval-sheet")
        XCTAssertFalse(sheet.waitForExistence(timeout: 3), "the prompt came up over the popover")
        let agent = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "workspace-tab-agent:")).firstMatch
        XCTAssertTrue(agent.waitForExistence(timeout: 5), app.debugDescription)
        agent.tap()
        await waitForSheet(app, open, early)
        let deny = element(app, "browser-approval-deny")
        waitUntilEnabled(deny)
        deny.tap()
        waitUntilGone(sheet)
        let outcome = try await open.value
        XCTAssertEqual(outcome.code, "siteDenied", "\(outcome)")
    }
}
