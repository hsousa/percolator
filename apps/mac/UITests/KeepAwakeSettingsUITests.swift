import PercolatorProtocol
import XCTest

/// #714: Settings > Agents > Stay awake while agents work writes the host's `host.keepAwake` (`host.setSetting`); on by
/// default, off and back on.
final class KeepAwakeSettingsUITests: PercolatorUITestCase {
    private func keepAwake() async throws -> Bool? {
        try await daemon.withConnection { _, welcome in welcome.snapshot.hostSettings?.keepAwake }
    }

    func testTheToggleTurnsKeepAwakeOffAndOn() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openSettings(tab: "Agents", pane: "agents-pane")
        let toggle = element("agents-keep-awake")
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "no keep-awake toggle")
        XCTAssertEqual("\(toggle.value ?? "")", "1", "on by default")

        toggle.click()
        _ = try await daemon.poll("host.keepAwake off", timeout: .seconds(10)) { try await self.keepAwake() == false ? true : nil }
        toggle.click()
        _ = try await daemon.poll("host.keepAwake on", timeout: .seconds(10)) { try await self.keepAwake() == true ? true : nil }
    }

    /// #1666: Settings > Agents > Sleep hidden tabs writes `browser.sleepTabs`; on by default, off and back on.
    func testTheToggleTurnsSleepingTabsOffAndOn() async throws {
        func sleeps() async throws -> Bool? {
            try await daemon.withConnection { _, welcome in welcome.snapshot.hostSettings?.browserSleepTabs }
        }
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        openSettings(tab: "Agents", pane: "agents-pane")
        let toggle = element("agents-browser-sleep")
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "no sleep toggle")
        XCTAssertEqual("\(toggle.value ?? "")", "1", "on by default")

        toggle.click()
        _ = try await daemon.poll("browser.sleepTabs off", timeout: .seconds(10)) { try await sleeps() == false ? true : nil }
        toggle.click()
        _ = try await daemon.poll("browser.sleepTabs on", timeout: .seconds(10)) { try await sleeps() == true ? true : nil }
    }
}
