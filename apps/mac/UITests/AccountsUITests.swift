import PercolatorClient
import PercolatorProtocol
import XCTest

/// Accounts live in the harness daemon's throwaway `PERCOLATOR_HOME`, so nothing touches the real `~/.claude`. The real
/// `/login` is never exercised: the login terminal runs the fake `claude`.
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

    @MainActor func testAddingAnAccountInSettingsListsItAndOpensItsLoginTerminal() async throws {
        try installRecordedFakeClaude()
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        XCTAssertTrue(element("project-header-demo").waitForExistence(timeout: 20))

        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(element("accounts-pane").waitForExistence(timeout: 10))
        XCTAssertTrue(element("account-row-default").exists)

        element("add-account-button").click()
        let label = element("account-label")
        XCTAssertTrue(label.waitForExistence(timeout: 5))
        label.click()
        label.typeText("Work")
        element("add-account-confirm").click()

        // The login terminal opens; cancel it (no real sign-in).
        XCTAssertTrue(element("account-login-hint").waitForExistence(timeout: 20))
        element("account-login-done").click()
        XCTAssertTrue(element("account-row-work").waitForExistence(timeout: 10))
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element("account-login-hint"))
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed)
    }

    @MainActor func testNewSessionOffersTheAccountAndTheSessionShowsItsPin() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        _ = try await createAccount("Work")
        launchApp()

        XCTAssertTrue(element("new-session-demo").waitForExistence(timeout: 20))
        element("new-session-demo").click()
        let name = element("new-session-name")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.click()
        name.typeText("billing")

        let picker = app.popUpButtons.matching(identifier: "account-picker").firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.click()
        app.menuItems["Work"].click()
        element("new-session-create").click()

        XCTAssertTrue(element("session-row-billing").waitForExistence(timeout: 20))
        let pin = element("session-account-pin")
        XCTAssertTrue(pin.waitForExistence(timeout: 10))
        XCTAssertTrue(pin.isEnabled)
        let showsWork = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS 'Work'"), object: pin)
        XCTAssertEqual(XCTWaiter().wait(for: [showsWork], timeout: 10), .completed)
        // The daemon holds the pin.
        let (client, welcome) = try await daemon.connect()
        await client.close()
        XCTAssertEqual(welcome.snapshot.sessions.first { $0.name == "billing" }?.accountID, "work")
    }

    @MainActor func testThePinLocksOnceTheSessionHasAConversation() async throws {
        try installRecordedFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let account = try await createAccount("Work")
        let (client, _) = try await daemon.connect()
        defer { Task { await client.close() } }
        _ = try await client.request(.sessionSetAccount(SetAccountParams(sessionID: seed.sessions[0].id, accountID: account)))
        let agent = seed.sessions[0].agents[0].id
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
        XCTAssertTrue(element("session-row-main").waitForExistence(timeout: 20))
        element("session-row-main").click()
        let pin = element("session-account-pin")
        XCTAssertTrue(pin.waitForExistence(timeout: 10))
        let locked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"), object: pin)
        XCTAssertEqual(XCTWaiter().wait(for: [locked], timeout: 10), .completed)
    }
}
