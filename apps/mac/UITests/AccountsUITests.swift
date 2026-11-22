import PercolatorClient
import PercolatorProtocol
import XCTest

/// Accounts live in the harness daemon's throwaway `PERCOLATOR_HOME`, so nothing touches the real `~/.claude`. The real
/// browser is never opened (`-UITesting`): the fake `claude auth login` finishes when the test calls
/// `finishBrowserLogin()`.
final class AccountsUITests: PercolatorUITestCase {
    /// Registers an account through a client (as another Mac client would), returning its id.
    private func createAccount(_ label: String) async throws -> AccountID {
        let (client, _) = try await daemon.connect()
        defer { Task { await client.close() } }
        guard case let .account(account) = try await client.request(.accountCreate(AccountCreateParams(label: label))) else {
            throw ClientError.unexpectedResponse
        }
        return account.id
    }

    private func openAccountsPane() {
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(element("accounts-pane").waitForExistence(timeout: 10))
    }

    private func addAccount(_ label: String) {
        element("add-account-button").click()
        let field = element("account-label")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        field.typeText(label)
        element("add-account-confirm").click()
    }

    private func waitUntilGone(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }

    func testAddingAnAccountSignsItInThroughTheBrowser() async throws {
        try installLoginFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(element("project-header-demo").waitForExistence(timeout: 20))
        openAccountsPane()
        XCTAssertTrue(element("account-row-default").exists)
        // A Claude-only host keeps the single list: one default picker, no provider sections.
        XCTAssertTrue(element("accounts-default-picker").exists)
        XCTAssertFalse(element("accounts-default-picker-claude").exists)

        addAccount("Work")
        XCTAssertFalse(element("add-account-provider").exists, "a Claude-only host asks for the provider")
        XCTAssertTrue(element("account-login-waiting").waitForExistence(timeout: 20))
        XCTAssertTrue(element("account-login-open").exists)
        XCTAssertTrue(element("account-login-copy").exists)
        // The fake handed its loopback link to `BROWSER`: this Mac's sign-in finishes through the CLI's listener, and the
        // sheet never asks for a code (the fake still prints the paste prompt).
        XCTAssertFalse(element("account-login-code").waitForExistence(timeout: 3), "a loopback sign-in asks for a code")

        try finishBrowserLogin()
        XCTAssertTrue(waitUntilGone(element("account-login-waiting"), timeout: 20))
        XCTAssertTrue(element("account-row-work").staticTexts["ui@example.com"].waitForExistence(timeout: 10))
    }

    func testPastingTheCodeFinishesTheSignInAndAWrongCodeAsksAgain() async throws {
        // A CLI that never calls `BROWSER`: the daemon falls back to the printed link and the paste flow.
        try installLoginFakeClaude(callsBrowser: false)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(element("project-header-demo").waitForExistence(timeout: 20))
        openAccountsPane()

        addAccount("Work")
        let code = element("account-login-code")
        XCTAssertTrue(code.waitForExistence(timeout: 20))
        code.click()
        code.typeText("wrong-code\r")
        let status = element("account-login-code-status")
        let rejected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'didn' OR value CONTAINS 'didn'"), object: status)
        XCTAssertEqual(XCTWaiter().wait(for: [rejected], timeout: 20), .completed)

        code.click()
        code.typeText("good-code\r")
        XCTAssertTrue(waitUntilGone(element("account-login-waiting"), timeout: 20))
        XCTAssertTrue(element("account-row-work").staticTexts["ui@example.com"].waitForExistence(timeout: 10))
    }

    func testCancellingANewAccountsSignInRemovesTheAccount() async throws {
        try installLoginFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(element("project-header-demo").waitForExistence(timeout: 20))
        openAccountsPane()

        addAccount("Work")
        XCTAssertTrue(element("account-login-waiting").waitForExistence(timeout: 20))
        element("account-login-cancel").click()
        XCTAssertTrue(waitUntilGone(element("account-login-waiting")))
        XCTAssertTrue(waitUntilGone(element("account-row-work"), timeout: 20))
        let (client, welcome) = try await daemon.connect()
        await client.close()
        XCTAssertTrue(welcome.snapshot.accounts.filter { !Account.isSystem($0.id) }.isEmpty)
    }

    func testSigningAnExistingAccountInUsesTheSameSheetWithoutTheName() async throws {
        try installLoginFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try await createAccount("Work")
        launchApp()
        XCTAssertTrue(element("project-header-demo").waitForExistence(timeout: 20))
        openAccountsPane()

        let row = element("account-row-work")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.buttons["Sign In"].click()
        XCTAssertTrue(element("account-login-waiting").waitForExistence(timeout: 20))
        XCTAssertFalse(element("account-label").exists)
        try finishBrowserLogin()
        XCTAssertTrue(waitUntilGone(element("account-login-waiting"), timeout: 20))
        XCTAssertTrue(row.staticTexts["ui@example.com"].waitForExistence(timeout: 10))
    }

    func testNewSessionOffersTheAccountAndTheRowNamesIt() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try await createAccount("Work")
        launchApp()

        newSessionButton().click()
        let name = element("new-session-name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.click()
        name.typeText("billing")

        let picker = element("new-session-account")
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.click()
        app.menuItems["Work"].click()
        element("new-session-create").click()

        XCTAssertTrue(element("session-row-billing").waitForExistence(timeout: 20))
        // The pick differs from the project's default, so the row names it.
        let showsWork = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS 'Account: Work'"), object: element("session-row-billing"))
        XCTAssertEqual(XCTWaiter().wait(for: [showsWork], timeout: 10), .completed)
        // The daemon holds the pin.
        let (client, welcome) = try await daemon.connect()
        await client.close()
        XCTAssertEqual(welcome.snapshot.sessions.first { $0.name == "billing" }?.accountID, "work")
    }

    func testTheAccountMenuAsksBeforeSwitchingAStartedSession() async throws {
        try installRecordedFakeClaude()
        // A worktree session: the account menu is a row's, and the home is the project header, not a row.
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "billing"])
        let account = try await createAccount("Work")
        let (client, _) = try await daemon.connect()
        defer { Task { await client.close() } }
        _ = try await client.request(.sessionSetAccount(SetAccountParams(sessionID: seed.sessions[1].id, accountID: account)))
        let agent = seed.sessions[1].agents[0].id
        let (_, events) = try await client.subscribe(agent: agent)
        try await client.prompt("hello", to: agent)
        // Bounded: a turn that never completes fails the test instead of hanging it.
        let completed = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await streamed in events { if case .turnCompleted = streamed.event { return true } }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(60))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        XCTAssertTrue(completed, "the turn didn't complete within 60s")

        launchApp()
        XCTAssertTrue(element("session-row-billing").waitForExistence(timeout: 20))
        element("session-row-billing").rightClick()
        let menu = app.menuItems["Account"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.click()
        // The choices stay enabled on a started session; another one asks before ending the conversation.
        let choice = app.menuItems["System"]
        XCTAssertTrue(choice.waitForExistence(timeout: 10))
        XCTAssertTrue(choice.isEnabled)
        choice.click()
        let confirm = element("account-switch-confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        confirm.click()

        let sessionID = seed.sessions[1].id
        let switched = try await daemon.poll("the restart switch to System", timeout: .seconds(20)) { () -> Session? in
            guard let session = try await daemon.sessions().first(where: { $0.id == sessionID }),
                  session.accountID == nil, session.agents.allSatisfy({ $0.conversationID == nil }) else { return nil }
            return session
        }
        XCTAssertNil(switched.accountID)
    }

    /// Settings > Accounts follows the host picker: a remote's accounts show (not This Mac's), and back.
    func testRemoteHostAccountsRetarget() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try await daemon.createAccount("Local")
        let remote = try await startRemoteDaemon()
        _ = try await remote.seed(projectName: "remote", sessions: ["remote-main"])
        _ = try await remote.createAccount("Studioacct")
        launchApp()
        XCTAssertTrue(element("project-header-demo").waitForExistence(timeout: 20))
        try await addAndPairRemote(remote, name: "Studio")
        XCTAssertTrue(projectHeader("remote").waitForExistence(timeout: 20))

        // The window shows Studio, so Settings opens on it: its account, not This Mac's.
        openSettings(tab: "Accounts", pane: "accounts-pane")
        XCTAssertTrue(element("account-row-studioacct").waitForExistence(timeout: 10))
        XCTAssertFalse(element("account-row-local").exists, "This Mac's account shows under the remote host")

        pickSettingsHost("This Mac")
        XCTAssertTrue(element("account-row-local").waitForExistence(timeout: 10))
        XCTAssertTrue(element("account-row-studioacct").waitForNonExistence(timeout: 10))
    }
}

/// Settings > Accounts on a host with a second provider (`extraProviders`: Claude-backed "Codex", #222): a section per
/// provider, each with its own default picker and System row, and Add Account asks for the provider.
final class AccountsTwoProvidersUITests: PercolatorUITestCase {
    override func makeDaemon() throws -> TestDaemon { try TestDaemon(extraProviders: ["codex"]) }

    func testEachProviderHasItsOwnSectionAndDefault() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let codexAccount = try await daemon.createAccount("Cx", provider: "codex")
        launchApp()
        XCTAssertTrue(element("project-header-demo").waitForExistence(timeout: 20))
        openSettings(tab: "Accounts", pane: "accounts-pane")

        for id in ["claude", "codex"] {
            XCTAssertTrue(element("accounts-default-picker-\(id)").waitForExistence(timeout: 10), "no \(id) default picker")
            XCTAssertTrue(element("account-row-default-\(id)").exists, "no \(id) System row")
        }
        XCTAssertFalse(element("accounts-default-picker").exists, "the single list's picker shows beside the sections")
        XCTAssertTrue(element("account-row-\(codexAccount)").exists)

        // Codex's picker sets Codex's default, not Claude's.
        let picker = app.popUpButtons.matching(identifier: "accounts-default-picker-codex").firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.click()
        app.menuItems["Cx"].click()
        let defaults = try await daemon.poll("codex's default", timeout: .seconds(10)) { () -> [ProviderID: AccountID]? in
            let (client, welcome) = try await daemon.connect()
            await client.close()
            let ids = welcome.snapshot.defaultAccountIDs
            return ids[ProviderID("codex")] == codexAccount ? ids : nil
        }
        XCTAssertNil(defaults[.claude], "picking Codex's default changed Claude's")

        element("add-account-button").click()
        XCTAssertTrue(element("add-account-provider").waitForExistence(timeout: 5), "Add Account doesn't ask for the provider")
        element("account-login-cancel").click()
    }
}
