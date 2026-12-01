import XCTest

/// What the harness's ask came to, readable while it may still run.
private final class AskOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?
    var value: String? { lock.withLock { stored } }
    func set(_ value: String) { lock.withLock { stored = value } }
}

/// Person approvals on the phone (#1141, ADR 0005): a paired phone is the person. The fixture is paired first, then
/// restarted with the person-only gate on (`harness.personGate`: with it on, pairing is itself person-only); a plain
/// local client of it then asks for a person-only host setting (`harness.personAsk`). The shown host's sheet answers it
/// (same words and ids as the Mac's `PersonApprovalUITests`), and nothing is notified while it shows.
final class PersonApprovalUITests: PercolatorCompanionUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    func testAPersonOnlyRequestShowsTheSheetAndDenyAnswersIt() async throws {
        let fixture = try await startFixture(FixtureSpec(project: "demo"))
        let app = launchApp(pairedWith: fixture)
        XCTAssertTrue(element(app, "session-row-demo").waitForExistence(timeout: 30), app.debugDescription)
        try await harness.personGate(fixture)

        // Detached: the XCUI waits block the main actor.
        let client = harness!
        let early = AskOutcome()
        let ask = Task.detached {
            do {
                let outcome = try await client.personAsk(fixture)
                early.set("\(outcome)")
                return outcome
            } catch {
                early.set("\(error)")
                throw error
            }
        }
        // The app links again by itself; the daemon replays the pending request after the Welcome.
        let sheet = element(app, "person-approval-sheet")
        guard sheet.waitForExistence(timeout: 60) else {
            XCTFail("no sheet; the ask: \(early.value ?? "still waiting")\n\(app.debugDescription)")
            return
        }
        XCTAssertTrue(element(app, "person-approval-summary").exists)
        XCTAssertTrue(element(app, "person-approval-host").exists, "the sheet names the host")
        XCTAssertTrue(element(app, "person-approval-origin").exists)
        // On screen: not notified too (`PersonApprovalNotices.visibleHosts`).
        let notified = app.descendants(matching: .any).matching(identifier: "debug.notification")
            .matching(NSPredicate(format: "label CONTAINS 'Approval needed'")).firstMatch
        XCTAssertFalse(notified.exists, "a request on screen was notified too")

        let deny = element(app, "person-approval-deny")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: deny)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 10), .completed, "the buttons never armed")
        deny.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: sheet)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed, "the sheet stayed")
        let outcome = try await ask.value
        XCTAssertEqual(outcome, PersonOutcome(outcome: "refused", code: "personDenied"))
        XCTAssertFalse(notified.exists, "the answered request was notified")
    }
}
