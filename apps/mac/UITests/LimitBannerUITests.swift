import PercolatorProtocol
import XCTest

final class LimitBannerUITests: PercolatorUITestCase {
    /// A fake `claude` that answers the first prompt with a rejected `rate_limit_event` and a 429 error result (what the
    /// real CLI prints when the five-hour limit is hit), then idles. `claude.binaryPath` is global-only: `config.json`.
    private func installLimitFakeClaude() throws {
        let resetsAt = Int(Date().timeIntervalSince1970) + 3600
        let turn = daemon.home.appending(path: "limit-turn.jsonl")
        try """
        {"type":"system","subtype":"init","cwd":"/work/project","session_id":"bcaaf952-1190-46ac-8fc4-cd91862b53be","tools":[],"mcp_servers":[],"model":"claude-haiku-5-5","permissionMode":"auto"}
        {"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":\(resetsAt),"rateLimitType":"five_hour","isUsingOverage":false},"session_id":"bcaaf952-1190-46ac-8fc4-cd91862b53be"}
        {"type":"result","subtype":"success","is_error":true,"api_error_status":429,"result":"You've hit your limit","duration_ms":1,"total_cost_usd":0}

        """.write(to: turn, atomically: true, encoding: .utf8)
        let script = daemon.home.appending(path: "fake-claude-limit")
        try "#!/bin/zsh -f\n\(Self.awaitPrompt)\ncat \(turn.path)\nwhile IFS= read -r input; do :; done\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try #"{"claude":{"binaryPath":"\#(script.path)"}\#(TestDaemon.hostToolsOff)}"#.write(to: daemon.home.appending(path: "config.json"), atomically: true, encoding: .utf8)
    }

    /// Selects `limited`, sends one prompt and waits for the limit banner: the session then has a conversation.
    private func hitTheLimit() {
        XCTAssertTrue(element("session-row-limited").waitForExistence(timeout: 20))
        element("session-row-limited").click()
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("hello")
        element("composer-send").click()
        XCTAssertTrue(element("limit-banner").waitForExistence(timeout: 20))
    }

    /// The limited session as the daemon has it now.
    private func limitedSession(_ id: SessionID) async throws -> Session? {
        try await daemon.sessions().first { $0.id == id }
    }

    /// Opens the banner's Switch account and picks `account`, which asks first on this started session.
    private func chooseFromTheBanner(_ account: AccountID) {
        let menu = element("limit-switch-account")
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.click()
        let choice = element("limit-switch-account-\(account)")
        XCTAssertTrue(choice.waitForExistence(timeout: 10))
        choice.click()
    }

    func testAHitLimitShowsTheBannerAndTheRowBadgeWithNoOtherAccountToOffer() async throws {
        try installLimitFakeClaude()
        // A worktree session: the row's badge is read below (every session is a row of its own).
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "limited"])
        launchApp()
        hitTheLimit()
        XCTAssertTrue(app.staticTexts["Session limit reached"].waitForExistence(timeout: 5))
        XCTAssertTrue(element("limit-usage").exists)
        // No other account to switch to (System is the session's own).
        XCTAssertFalse(element("limit-switch-account").exists)

        // The sidebar row says so too (its combined label carries the state, as for Unread).
        let limited = NSPredicate(format: "label CONTAINS %@", "Limit reached")
        let row = XCTNSPredicateExpectation(predicate: limited, object: element("session-row-limited"))
        XCTAssertEqual(XCTWaiter().wait(for: [row], timeout: 20), .completed)
    }

    func testSwitchingAStartedSessionAsksAndStartsANewConversation() async throws {
        try installLimitFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "limited"])
        let account = try await daemon.createAccount("Work")
        let sessionID = seed.sessions[1].id
        launchApp()
        hitTheLimit()
        _ = try await daemon.poll("the conversation", timeout: .seconds(20)) { () -> Session? in
            guard let session = try await limitedSession(sessionID), session.agents.contains(where: { $0.conversationID != nil }) else { return nil }
            return session
        }

        chooseFromTheBanner(account)
        let confirm = element("account-switch-confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        confirm.click()

        let switched = try await daemon.poll("the restart switch", timeout: .seconds(20)) { () -> Session? in
            guard let session = try await limitedSession(sessionID), session.agents.first?.accountID == account,
                  session.agents.allSatisfy({ $0.conversationID == nil }) else { return nil }
            return session
        }
        XCTAssertEqual(switched.agents.first?.accountID, account)
        // The limit was the old account's: the banner goes with it.
        waitUntilGone("limit-banner", timeout: 20)
    }

    func testCancellingTheSwitchKeepsTheAccountAndTheConversation() async throws {
        try installLimitFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main", "limited"])
        let account = try await daemon.createAccount("Work")
        let sessionID = seed.sessions[1].id
        launchApp()
        hitTheLimit()
        let started = try await daemon.poll("the conversation", timeout: .seconds(20)) { () -> Session? in
            guard let session = try await limitedSession(sessionID), session.agents.contains(where: { $0.conversationID != nil }) else { return nil }
            return session
        }

        chooseFromTheBanner(account)
        let cancel = element("account-switch-cancel")
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        cancel.click()
        waitUntilGone("account-switch-cancel")

        let found = try await limitedSession(sessionID)
        let after = try XCTUnwrap(found)
        XCTAssertNil(after.agents.first?.accountID)
        XCTAssertEqual(after.agents.map(\.conversationID), started.agents.map(\.conversationID))
        XCTAssertTrue(element("limit-banner").exists)
    }
}
