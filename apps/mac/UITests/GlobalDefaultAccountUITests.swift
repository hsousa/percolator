import PercolatorClient
import PercolatorProtocol
import XCTest

/// The host-wide default account (#142): picked in Settings > Accounts, it is what New Session starts on in a project
/// without its own default, and a row on it names no account. No real `claude` or browser: accounts are registered
/// through a client, as in `AccountsUITests`.
final class GlobalDefaultAccountUITests: PercolatorUITestCase {
    /// Registers an account through a client (as another Mac client would), returning its id.
    private func createAccount(_ label: String) async throws -> AccountID {
        let (client, _) = try await daemon.connect()
        defer { Task { await client.close() } }
        guard case let .account(account) = try await client.request(.accountCreate(AccountCreateParams(label: label))) else {
            throw ClientError.unexpectedResponse
        }
        return account.id
    }

    private func setGlobalDefault(_ id: AccountID?) async throws {
        let (client, _) = try await daemon.connect()
        defer { Task { await client.close() } }
        _ = try await client.request(.accountSetDefault(SetDefaultAccountParams(accountID: id)))
    }

    /// Polls the daemon (up to 10 s) until the project's stored default is `expected`; returns the last value read.
    private func projectDefault(_ id: ProjectID, becomes expected: AccountID?) async throws -> AccountID? {
        var value: AccountID?
        for _ in 0..<40 {
            let (client, welcome) = try await daemon.connect()
            await client.close()
            value = welcome.snapshot.projects.first { $0.id == id }?.defaultAccountID
            if value == expected { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        return value
    }

    /// Waits until the element's accessibility value contains `text`, or the timeout passes.
    private func waitForValue(of element: XCUIElement, toContain text: String, timeout: TimeInterval = 10) -> Bool {
        let predicate = NSPredicate(format: "value CONTAINS %@", text)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    /// Opens New Session for `demo`, names it and returns the sheet's account picker.
    private func openNewSession(named name: String) -> XCUIElement {
        newSessionButton().click()
        let field = element("new-session-name")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        field.typeText(name)
        let picker = element("new-session-account")
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        return picker
    }

    func testTheGlobalDefaultSeedsNewSessionsAndTheirRowsNameOnlyADeviation() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try await createAccount("Work")
        launchApp()
        XCTAssertTrue(projectHeader().waitForExistence(timeout: 20))

        // Settings > Accounts: pick Work as the default for new sessions.
        openSettings(tab: "Accounts", pane: "accounts-pane")
        let globalPicker = app.popUpButtons.matching(identifier: "accounts-default-picker").firstMatch
        XCTAssertTrue(globalPicker.waitForExistence(timeout: 10))
        globalPicker.click()
        app.menuItems["Work"].click()
        // The picker follows the daemon's `accounts.default` event.
        XCTAssertTrue(waitForValue(of: globalPicker, toContain: "Work"))
        closeSettings(pane: "accounts-pane")

        // A project without its own default starts new sessions on Work.
        let picker = openNewSession(named: "billing")
        XCTAssertTrue(waitForValue(of: picker, toContain: "Work", timeout: 5))
        element("new-session-create").click()
        let billing = element("session-row-billing")
        XCTAssertTrue(billing.waitForExistence(timeout: 20))
        // On the default, so the row names no account: it holds for a second.
        let namesWork = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'Account: Work'"), object: billing)
        namesWork.isInverted = true
        XCTAssertEqual(XCTWaiter().wait(for: [namesWork], timeout: 1), .completed)

        // Picking System deviates from the global default, so that row names it.
        let other = openNewSession(named: "personal")
        other.click()
        // Claude's System: the harness's unavailable Codex lists its own System row, disabled (#457).
        app.menuItems.matching(NSPredicate(format: "title == 'System' AND isEnabled == true")).firstMatch.click()
        element("new-session-create").click()
        let personal = element("session-row-personal")
        XCTAssertTrue(personal.waitForExistence(timeout: 20))
        let namesSystem = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'Account: System'"), object: personal)
        XCTAssertEqual(XCTWaiter().wait(for: [namesSystem], timeout: 10), .completed, "the row's label is \(personal.label)")

        let (client, welcome) = try await daemon.connect()
        await client.close()
        XCTAssertEqual(welcome.snapshot.defaultAccountID, "work")
        XCTAssertEqual(welcome.snapshot.sessions.first { $0.name == "billing" }?.accountID, "work")
        // The sheet sent "default" explicitly (not inheriting Work); a session pinned to Default stores no account.
        let personalSession = try XCTUnwrap(welcome.snapshot.sessions.first { $0.name == "personal" })
        XCTAssertNil(personalSession.accountID)
    }

    func testAProjectsExplicitDefaultWinsOverTheGlobalDefault() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let work = try await createAccount("Work")
        try await setGlobalDefault(work)
        launchApp()
        XCTAssertTrue(element("project-header-demo").waitForExistence(timeout: 20))

        // The project's menu: Default Account > System (explicit, not "Use global default (Work)").
        element("project-header-demo").rightClick()
        let menu = app.menuItems["Default Account"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.click()
        XCTAssertTrue(app.menuItems["Use global default (Work)"].waitForExistence(timeout: 5), "items: \(app.menuItems.allElementsBoundByIndex.map(\.title))")
        // The header menu's Account submenu (the home's account) has a System item too: take Default Account's.
        menu.menuItems["System"].click()
        // The menu shows no lasting state to wait on: read the project's default through the daemon.
        let stored = try await projectDefault(seed.project.id, becomes: Account.defaultID)
        XCTAssertEqual(stored, Account.defaultID)
        // The sheet reads the project once, when it opens. The app's mirror already holds it: `setProjectDefaultAccount`
        // upserts its own answer, which the daemon sends as it stores the value the poll above just read.

        let picker = openNewSession(named: "billing")
        XCTAssertTrue(waitForValue(of: picker, toContain: "System", timeout: 5))
    }
}
