import PercolatorClient
import PercolatorProtocol
import XCTest

/// Per-site browser approval (#321) against the harness daemon. The agent is a real `.tool` connection
/// (`ToolConnectionHelper`, token from the running agent's MCP config) sending `browser.open` for a site the project has
/// no decision on: the daemon gates it before any browser host work, so the prompt and its outcome need no host. The
/// site is under `.test` so an allowed tab loads nothing real.
final class BrowserApprovalUITests: PercolatorUITestCase {
    private static let url = "https://approval.test/start"
    private static let site = "approval.test"

    /// Seeds a project, starts the app on its root session, prompts the root session's agent once so the fake `claude` runs (its MCP grant
    /// lives as long as that process) and connects as that agent.
    private func start() async throws -> (home: Session, tool: ToolConnectionHelper) {
        try installRecordedFakeClaude()
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try askForPublicSites()
        launchApp()
        selectRoot()
        waitForRootTitle()
        let (client, _) = try await daemon.connect()
        try await client.prompt("hello", to: seed.root.agents[0].id)
        await client.close()
        let tool = try await ToolConnectionHelper.connect(home: daemon.home)
        addTeardownBlock { await tool.close() }
        return (seed.root, tool)
    }

    /// Public sites pass unasked by default (#962): add `ask` to the fake claude's config (the daemon reads it per check).
    private func askForPublicSites() throws {
        let file = daemon.home.appending(path: "config.json")
        var config = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        config["browser"] = ["publicSites": "ask"]
        try JSONSerialization.data(withJSONObject: config).write(to: file)
    }

    private func waitUntilEnabled(_ identifier: String) {
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: element(identifier))
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 10), .completed, "\(identifier) never armed")
    }

    private func awaitSheet() {
        XCTAssertTrue(element("browser-approval-sheet").waitForExistence(timeout: 30), "no approval sheet")
        XCTAssertTrue(element("browser-approval-first-grant").exists, "the first grant shows no account-risk line")
    }

    func testAllowDismissesTheSheetAndTheSecondOpenIsNotPrompted() async throws {
        let (home, tool) = try await start()
        let first = tool.open(session: home.id, url: Self.url)
        awaitSheet()
        waitUntilEnabled("browser-approval-allow")
        element("browser-approval-allow").click()
        waitUntilGone("browser-approval-sheet")
        let opened = await first.value
        XCTAssertEqual(opened, .opened)

        // The site is decided: another page of it opens at once, with no prompt.
        let second = await tool.open(session: home.id, url: "https://approval.test/other").value
        XCTAssertEqual(second, .opened)
        XCTAssertFalse(element("browser-approval-sheet").waitForExistence(timeout: 2), "a decided site prompted again")
    }

    func testDenyDismissesTheSheetAndTheOpenFails() async throws {
        let (home, tool) = try await start()
        let first = tool.open(session: home.id, url: Self.url)
        awaitSheet()
        waitUntilEnabled("browser-approval-deny")
        element("browser-approval-deny").click()
        waitUntilGone("browser-approval-sheet")
        let outcome = await first.value
        XCTAssertEqual(outcome, .refused(.siteDenied))
        // A denial is remembered: the next try fails without a prompt.
        let again = await tool.open(session: home.id, url: Self.url).value
        XCTAssertEqual(again, .refused(.siteDenied))
        XCTAssertFalse(element("browser-approval-sheet").waitForExistence(timeout: 2))
    }

    func testSettingsListsTheGrantAndRevokeRemovesIt() async throws {
        let (home, tool) = try await start()
        let first = tool.open(session: home.id, url: Self.url)
        awaitSheet()
        waitUntilEnabled("browser-approval-allow")
        element("browser-approval-allow").click()
        waitUntilGone("browser-approval-sheet")
        _ = await first.value

        openSettings(tab: "Browser sites", pane: "browser-sites-pane")
        let row = element("browser-site-\(Self.site)")
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the pane lists no \(Self.site)")
        XCTAssertTrue(element("browser-site-\(Self.site)-clear").exists)
        XCTAssertTrue(element("browser-sites-public-picker").exists)
        XCTAssertFalse(element("browser-sites-unsaved-notice").exists, "the healthy grants file shows the unsaved notice")
        element("browser-site-\(Self.site)-revoke").click()
        waitUntilGone("browser-site-\(Self.site)")
        XCTAssertTrue(element("browser-sites-empty").waitForExistence(timeout: 10), "an empty list shows no note")
    }
}
