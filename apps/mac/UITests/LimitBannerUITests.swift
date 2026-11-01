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
        try #"{"claude":{"binaryPath":"\#(script.path)"}\#(TestDaemon.codexOff)}"#.write(to: daemon.home.appending(path: "config.json"), atomically: true, encoding: .utf8)
    }

    func testAHitLimitShowsTheBannerAndLocksTheAccount() async throws {
        try installLimitFakeClaude()
        // A worktree session: the row's badge is read below (the home is the project header, not a row).
        _ = try await daemon.seed(projectName: "demo", sessions: ["main", "limited"])
        launchApp()
        XCTAssertTrue(element("session-row-limited").waitForExistence(timeout: 20))
        element("session-row-limited").click()
        XCTAssertTrue(element("agent-surface").waitForExistence(timeout: 10))
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("hello")
        element("composer-send").click()

        XCTAssertTrue(element("limit-banner").waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Session limit reached"].waitForExistence(timeout: 5))
        XCTAssertTrue(element("limit-usage").exists)
        // The session has a conversation now, so its account is locked: nothing to switch.
        XCTAssertFalse(element("limit-switch-account").exists)

        // The sidebar row says so too (its children's labels are the row's AXValue, as for Unread).
        let limited = NSPredicate(format: "value CONTAINS %@", "Limit reached")
        let row = XCTNSPredicateExpectation(predicate: limited, object: element("session-row-limited"))
        XCTAssertEqual(XCTWaiter().wait(for: [row], timeout: 20), .completed)
    }
}
