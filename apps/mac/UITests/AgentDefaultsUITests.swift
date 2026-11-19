import PercolatorProtocol
import XCTest

/// Host-wide agent defaults (#668): Settings > Agents sets each provider's default model, effort and mode on the host
/// (`host.setSetting`), Default goes back to the CLI's, and a project's Default names the host default it stands for.
final class AgentDefaultsUITests: PercolatorUITestCase {
    private func expectText(_ id: String, contains text: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let shown = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        let wait = XCTNSPredicateExpectation(predicate: shown, object: element(id))
        XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: timeout), .completed, "\(id) never showed \(text)", file: file, line: line)
    }

    /// Picks the menu item whose title starts with `title` from the popup `id`.
    private func pick(_ title: String, in id: String) {
        let popup = element(id)
        XCTAssertTrue(popup.waitForExistence(timeout: 10), "no \(id)")
        popup.click()
        let item = app.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", title)).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "\(id) has no \(title)")
        item.click()
    }

    private func claudeDefaults() async throws -> AgentSettings? {
        try await daemon.withConnection { _, welcome in welcome.snapshot.hostSettings?.agentDefaults?[.claude] }
    }

    func testAHostDefaultIsSetResetAndNamedUnderAProjectsDefault() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openSettings(tab: "Agents", pane: "agents-pane")
        expectText("agents-default-effort-claude", contains: "CLI default")

        pick("High", in: "agents-default-effort-claude")
        expectText("agents-default-effort-claude", contains: "High")
        _ = try await daemon.poll("Claude's host default effort", timeout: .seconds(10)) {
            try await self.claudeDefaults()?.effort == "high" ? true : nil
        }

        // A project left on Default names the host default.
        app.typeKey("w", modifierFlags: .command)
        openProjectSettings()
        expectText("settings-default-effort", contains: "High, host default")

        // Back to the CLI's own.
        openSettings(tab: "Agents", pane: "agents-pane")
        pick("CLI default", in: "agents-default-effort-claude")
        _ = try await daemon.poll("Claude's host default effort removed", timeout: .seconds(10)) {
            try await self.claudeDefaults()?.effort == nil ? true : nil
        }
    }

    /// Bypass is never offered as a host default (the daemon refuses it too).
    func testBypassIsNotOfferedAsAHostDefault() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openSettings(tab: "Agents", pane: "agents-pane")
        let mode = element("agents-default-mode-claude")
        XCTAssertTrue(mode.waitForExistence(timeout: 10))
        mode.click()
        XCTAssertTrue(app.menuItems["Plan"].waitForExistence(timeout: 5), "the mode picker has no Plan")
        XCTAssertFalse(app.menuItems["Bypass permissions"].exists, "the mode picker offers Bypass")
        app.typeKey(.escape, modifierFlags: [])
    }
}
